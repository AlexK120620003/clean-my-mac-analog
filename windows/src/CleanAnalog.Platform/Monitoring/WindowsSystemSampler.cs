using System.Diagnostics;
using System.Management;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using CleanAnalog.Core.Monitoring;

namespace CleanAnalog.Platform.Monitoring;

/// <summary>
/// Live numbers from Windows (spec 19): GetSystemTimes and NtQuerySystemInformation for CPU and
/// processes (one call for all processes, no handles opened), GlobalMemoryStatusEx and
/// GetPerformanceInfo for memory, PDH counters for disk and queue length, NetworkInterface for
/// traffic, GetSystemPowerStatus plus WMI root\wmi for the battery. Each reading is cheap; slow
/// parts (WMI, counter setup) are cached or done once.
/// </summary>
public sealed class WindowsSystemSampler : ISystemSampler
{
    CpuTimes? _lastCpu;
    CpuTimes[]? _lastCores;
    readonly ProcessCpuTracker _procCpu = new();
    readonly RateCounter _rx = new(), _tx = new();
    byte[] _procBuffer = new byte[1 << 20];
    readonly int _ownPid = Environment.ProcessId;
    readonly uint _ownSession;
    PerformanceCounter? _diskRead, _diskWrite, _queue;
    bool _countersTried;
    BatterySample? _batteryStatic;
    DateTimeOffset _batteryStaticAt;

    public WindowsSystemSampler()
    {
        ProcessIdToSessionId((uint)_ownPid, out _ownSession);
    }

    public SystemSample Sample(bool includeProcesses)
    {
        var now = DateTimeOffset.Now;
        var cpu = ReadCpu();
        long compressed = 0;
        var processes = includeProcesses ? ReadProcesses(now, out compressed) : [];
        var memory = ReadMemory(compressed);
        var (disk, queue) = ReadCounters();
        if (queue != null) cpu = cpu with { QueueLength = queue };
        long? free = null, total = null;
        try
        {
            var root = Path.GetPathRoot(Environment.GetFolderPath(Environment.SpecialFolder.Windows)) ?? "C:\\";
            var d = new DriveInfo(root);
            free = d.AvailableFreeSpace; total = d.TotalSize;
        }
        catch { }
        return new SystemSample
        {
            At = now,
            Cpu = cpu,
            Memory = memory,
            Disk = disk,
            Network = ReadNetwork(now),
            Battery = ReadBattery(now),
            Processes = processes,
            Uptime = TimeSpan.FromMilliseconds(Environment.TickCount64),
            SystemDiskFree = free,
            SystemDiskTotal = total,
        };
    }

    // ---------- CPU ----------

    CpuSample ReadCpu()
    {
        double total = 0, user = 0, kernel = 0;
        if (GetSystemTimes(out var idle, out var k, out var u))
        {
            var now = new CpuTimes((ulong)idle, (ulong)k, (ulong)u);
            if (_lastCpu is { } last) (total, user, kernel) = CpuLoad.Between(last, now);
            _lastCpu = now;
        }
        return new CpuSample(total, user, kernel, ReadCores());
    }

    IReadOnlyList<double> ReadCores()
    {
        int n = Environment.ProcessorCount;
        const int size = 48; // SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION
        var buf = new byte[n * size];
        if (NtQuerySystemInformation(8, buf, buf.Length, out _) != 0) return [];
        var cores = new CpuTimes[n];
        for (int i = 0; i < n; i++)
        {
            var o = i * size;
            cores[i] = new CpuTimes((ulong)BitConverter.ToInt64(buf, o), (ulong)BitConverter.ToInt64(buf, o + 8), (ulong)BitConverter.ToInt64(buf, o + 16));
        }
        var result = new double[n];
        if (_lastCores is { Length: var len } prev && len == n)
            for (int i = 0; i < n; i++) result[i] = CpuLoad.Between(prev[i], cores[i]).Total;
        _lastCores = cores;
        return result;
    }

    // ---------- Processes ----------

    IReadOnlyList<ProcessSample> ReadProcesses(DateTimeOffset now, out long compressed)
    {
        compressed = 0;
        if (!Environment.Is64BitProcess) return [];
        int status, needed;
        while ((status = NtQuerySystemInformation(5, _procBuffer, _procBuffer.Length, out needed)) == unchecked((int)0xC0000004))
            _procBuffer = new byte[Math.Max(needed + (64 << 10), _procBuffer.Length * 2)];
        if (status != 0) return [];

        var raw = new List<(ProcessTimes T, uint Session)>(400);
        int offset = 0;
        var handle = GCHandle.Alloc(_procBuffer, GCHandleType.Pinned);
        try
        {
            var basePtr = handle.AddrOfPinnedObject();
            while (true)
            {
                var p = basePtr + offset;
                int next = Marshal.ReadInt32(p, 0);
                long privateWs = Marshal.ReadInt64(p, 8);
                long create = Marshal.ReadInt64(p, 32);
                long userT = Marshal.ReadInt64(p, 40);
                long kernelT = Marshal.ReadInt64(p, 48);
                int nameLen = Marshal.ReadInt16(p, 56) & 0xFFFF;
                var namePtr = Marshal.ReadIntPtr(p, 64);
                int pid = (int)Marshal.ReadInt64(p, 80);
                uint session = (uint)Marshal.ReadInt32(p, 100);
                long ws = Marshal.ReadInt64(p, 144);
                string name = namePtr != IntPtr.Zero && nameLen > 0 ? Marshal.PtrToStringUni(namePtr, nameLen / 2) : pid == 0 ? "System Idle Process" : "System";
                if (name == "Memory Compression") compressed = ws;
                if (pid != 0) raw.Add((new ProcessTimes(pid, create, name, userT + kernelT, privateWs > 0 ? privateWs : ws), session));
                if (next == 0) break;
                offset += next;
            }
        }
        finally { handle.Free(); }

        var sessions = raw.ToDictionary(r => (r.T.Pid, r.T.CreateTime), r => r.Session);
        var withCpu = _procCpu.Update(raw.Select(r => r.T), now);
        return withCpu.Select(x =>
        {
            var other = sessions.TryGetValue((x.Process.Pid, x.Process.CreateTime), out var s) && s != _ownSession;
            return new ProcessSample(x.Process.Pid, x.Process.Name, x.CpuPercent, x.Process.MemoryBytes)
            {
                ProtectedReason = ProtectedProcesses.Reason(x.Process.Pid, x.Process.Name, _ownPid, other),
            };
        }).ToList();
    }

    // ---------- Memory ----------

    static MemorySample ReadMemory(long compressed)
    {
        var ms = new MEMORYSTATUSEX { dwLength = (uint)Marshal.SizeOf<MEMORYSTATUSEX>() };
        if (!GlobalMemoryStatusEx(ref ms)) return new MemorySample();
        long cached = 0, commit = 0, limit = 0;
        var pi = new PERFORMANCE_INFORMATION { cb = (uint)Marshal.SizeOf<PERFORMANCE_INFORMATION>() };
        if (K32GetPerformanceInfo(ref pi, pi.cb))
        {
            var page = (long)pi.PageSize;
            cached = (long)pi.SystemCache * page;
            commit = (long)pi.CommitTotal * page;
            limit = (long)pi.CommitLimit * page;
        }
        return new MemorySample
        {
            Total = (long)ms.ullTotalPhys,
            Available = (long)ms.ullAvailPhys,
            CommitTotal = commit,
            CommitLimit = limit,
            Cached = cached,
            Compressed = compressed,
            PageFileUsed = limit > 0 ? Math.Max(0, commit - ((long)ms.ullTotalPhys - (long)ms.ullAvailPhys)) : null,
            PageFileTotal = limit > 0 ? Math.Max(0, limit - (long)ms.ullTotalPhys) : null,
        };
    }

    // ---------- Disk and queue (PDH) ----------

    (DiskIoSample?, double?) ReadCounters()
    {
        if (!_countersTried)
        {
            _countersTried = true;
            try
            {
                _diskRead = new PerformanceCounter("PhysicalDisk", "Disk Read Bytes/sec", "_Total", readOnly: true);
                _diskWrite = new PerformanceCounter("PhysicalDisk", "Disk Write Bytes/sec", "_Total", readOnly: true);
                _diskRead.NextValue(); _diskWrite.NextValue();
            }
            catch { _diskRead = _diskWrite = null; }
            try { _queue = new PerformanceCounter("System", "Processor Queue Length", readOnly: true); _queue.NextValue(); }
            catch { _queue = null; }
        }
        DiskIoSample? disk = null;
        double? queue = null;
        try { if (_diskRead != null && _diskWrite != null) disk = new DiskIoSample(_diskRead.NextValue(), _diskWrite.NextValue()); } catch { }
        try { if (_queue != null) queue = _queue.NextValue(); } catch { }
        return (disk, queue);
    }

    // ---------- Network ----------

    NetworkSample? ReadNetwork(DateTimeOffset now)
    {
        try
        {
            long rx = 0, tx = 0;
            string? ip = null, name = null;
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up) continue;
                if (ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel) continue;
                var stats = ni.GetIPStatistics();
                rx += stats.BytesReceived; tx += stats.BytesSent;
                if (ip == null)
                {
                    var props = ni.GetIPProperties();
                    if (props.GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork))
                    {
                        ip = props.UnicastAddresses.FirstOrDefault(a => a.Address.AddressFamily == AddressFamily.InterNetwork)?.Address.ToString();
                        name = ni.Name;
                    }
                }
            }
            return new NetworkSample(_rx.Update(rx, now), _tx.Update(tx, now), rx, tx, ip, name);
        }
        catch { return null; }
    }

    // ---------- Battery ----------

    BatterySample ReadBattery(DateTimeOffset now)
    {
        if (!GetSystemPowerStatus(out var ps)) return BatterySample.None;
        if ((ps.BatteryFlag & 128) != 0 || ps.BatteryFlag == 255) return BatterySample.None;
        if (_batteryStatic == null || now - _batteryStaticAt > TimeSpan.FromMinutes(1))
        {
            _batteryStatic = ReadBatteryWmi();
            _batteryStaticAt = now;
        }
        return (_batteryStatic ?? new BatterySample()) with
        {
            Present = true,
            Percent = ps.BatteryLifePercent <= 100 ? ps.BatteryLifePercent : null,
            Charging = (ps.BatteryFlag & 8) != 0,
            OnAc = ps.ACLineStatus == 1,
            Remaining = ps.BatteryLifeTime > 0 ? TimeSpan.FromSeconds(ps.BatteryLifeTime) : null,
            BatterySaver = ps.SystemStatusFlag == 1,
        };
    }

    static BatterySample ReadBatteryWmi()
    {
        long? design = null, full = null;
        int? cycles = null;
        try
        {
            var scope = new ManagementScope(@"\\.\root\wmi");
            design = First(scope, "SELECT DesignedCapacity FROM BatteryStaticData", "DesignedCapacity");
            full = First(scope, "SELECT FullChargedCapacity FROM BatteryFullChargedCapacity", "FullChargedCapacity");
            var c = First(scope, "SELECT CycleCount FROM BatteryCycleCount", "CycleCount");
            cycles = c is > 0 ? (int)c : null;
        }
        catch { }
        return new BatterySample { Present = true, DesignCapacity = design is > 0 ? design : null, FullCapacity = full is > 0 ? full : null, Cycles = cycles };
    }

    static long? First(ManagementScope scope, string query, string prop)
    {
        try
        {
            using var s = new ManagementObjectSearcher(scope, new ObjectQuery(query)) { Options = { Timeout = TimeSpan.FromSeconds(3) } };
            foreach (ManagementBaseObject o in s.Get())
                using (o)
                    if (o[prop] is { } v) return Convert.ToInt64(v);
        }
        catch { }
        return null;
    }

    public void Dispose()
    {
        _diskRead?.Dispose(); _diskWrite?.Dispose(); _queue?.Dispose();
    }

    // ---------- Interop ----------

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

    [DllImport("ntdll.dll")]
    static extern int NtQuerySystemInformation(int infoClass, byte[] buffer, int length, out int returnLength);

    [DllImport("kernel32.dll")]
    static extern bool ProcessIdToSessionId(uint pid, out uint session);

    [StructLayout(LayoutKind.Sequential)]
    struct MEMORYSTATUSEX
    {
        public uint dwLength, dwMemoryLoad;
        public ulong ullTotalPhys, ullAvailPhys, ullTotalPageFile, ullAvailPageFile, ullTotalVirtual, ullAvailVirtual, ullAvailExtendedVirtual;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX m);

    [StructLayout(LayoutKind.Sequential)]
    struct PERFORMANCE_INFORMATION
    {
        public uint cb;
        public UIntPtr CommitTotal, CommitLimit, CommitPeak, PhysicalTotal, PhysicalAvailable, SystemCache, KernelTotal, KernelPaged, KernelNonpaged, PageSize;
        public uint HandleCount, ProcessCount, ThreadCount;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool K32GetPerformanceInfo(ref PERFORMANCE_INFORMATION pi, uint cb);

    [StructLayout(LayoutKind.Sequential)]
    struct SYSTEM_POWER_STATUS
    {
        public byte ACLineStatus, BatteryFlag, BatteryLifePercent, SystemStatusFlag;
        public int BatteryLifeTime, BatteryFullLifeTime;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS s);
}

/// <summary>Quit = ask the main window to close; Force Quit = terminate.</summary>
public sealed class WindowsProcessControl : IProcessControl
{
    public bool Quit(int pid)
    {
        try { using var p = Process.GetProcessById(pid); return p.CloseMainWindow(); }
        catch { return false; }
    }

    public bool ForceQuit(int pid)
    {
        try { using var p = Process.GetProcessById(pid); p.Kill(); return true; }
        catch { return false; }
    }
}
