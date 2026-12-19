using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

namespace CleanAnalog.Tracer;

// Layouts follow evntrace.h / evntcons.h / tdh.h. All structs are blittable and sequential, so
// the runtime lays them out exactly like the C compiler; Layout.Check() verifies the sizes.

[StructLayout(LayoutKind.Sequential)]
struct WNODE_HEADER
{
    public uint BufferSize;
    public uint ProviderId;
    public ulong HistoricalContext;
    public long TimeStamp;
    public Guid Guid;
    public uint ClientContext;
    public uint Flags;
}

[StructLayout(LayoutKind.Sequential)]
struct EVENT_TRACE_PROPERTIES
{
    public WNODE_HEADER Wnode;
    public uint BufferSize;
    public uint MinimumBuffers;
    public uint MaximumBuffers;
    public uint MaximumFileSize;
    public uint LogFileMode;
    public uint FlushTimer;
    public uint EnableFlags;
    public int AgeLimit;
    public uint NumberOfBuffers;
    public uint FreeBuffers;
    public uint EventsLost;
    public uint BuffersWritten;
    public uint LogBuffersLost;
    public uint RealTimeBuffersLost;
    public IntPtr LoggerThreadId;
    public uint LogFileNameOffset;
    public uint LoggerNameOffset;
}

[StructLayout(LayoutKind.Sequential)]
struct EVENT_TRACE_HEADER
{
    public ushort Size;
    public ushort FieldTypeFlags;
    public uint Version;
    public uint ThreadId;
    public uint ProcessId;
    public long TimeStamp;
    public Guid Guid;
    public ulong ProcessorTime;
}

[StructLayout(LayoutKind.Sequential)]
struct EVENT_TRACE
{
    public EVENT_TRACE_HEADER Header;
    public uint InstanceId;
    public uint ParentInstanceId;
    public Guid ParentGuid;
    public IntPtr MofData;
    public uint MofLength;
    public uint ClientContext;
}

[StructLayout(LayoutKind.Sequential)]
struct SYSTEMTIME
{
    public ushort Year, Month, DayOfWeek, Day, Hour, Minute, Second, Milliseconds;
}

[StructLayout(LayoutKind.Sequential)]
unsafe struct TIME_ZONE_INFORMATION
{
    public int Bias;
    public fixed char StandardName[32];
    public SYSTEMTIME StandardDate;
    public int StandardBias;
    public fixed char DaylightName[32];
    public SYSTEMTIME DaylightDate;
    public int DaylightBias;
}

[StructLayout(LayoutKind.Sequential)]
struct TRACE_LOGFILE_HEADER
{
    public uint BufferSize;
    public uint Version;
    public uint ProviderVersion;
    public uint NumberOfProcessors;
    public long EndTime;
    public uint TimerResolution;
    public uint MaximumFileSize;
    public uint LogFileMode;
    public uint BuffersWritten;
    public Guid LogInstanceGuid;
    public IntPtr LoggerName;
    public IntPtr LogFileName;
    public TIME_ZONE_INFORMATION TimeZone;
    public long BootTime;
    public long PerfFreq;
    public long StartTime;
    public uint ReservedFlags;
    public uint BuffersLost;
}

[StructLayout(LayoutKind.Sequential)]
struct EVENT_TRACE_LOGFILEW
{
    public IntPtr LogFileName;
    public IntPtr LoggerName;
    public long CurrentTime;
    public uint BuffersRead;
    public uint ProcessTraceMode;
    public EVENT_TRACE CurrentEvent;
    public TRACE_LOGFILE_HEADER LogfileHeader;
    public IntPtr BufferCallback;
    public uint BufferSize;
    public uint Filled;
    public uint EventsLost;
    public IntPtr EventRecordCallback;
    public uint IsKernelTrace;
    public IntPtr Context;
}

[StructLayout(LayoutKind.Sequential)]
struct EVENT_HEADER
{
    public ushort Size;
    public ushort HeaderType;
    public ushort Flags;
    public ushort EventProperty;
    public uint ThreadId;
    public uint ProcessId;
    public long TimeStamp;
    public Guid ProviderId;
    public ushort Id;
    public byte Version;
    public byte Channel;
    public byte Level;
    public byte Opcode;
    public ushort Task;
    public ulong Keyword;
    public ulong ProcessorTime;
    public Guid ActivityId;
}

[StructLayout(LayoutKind.Sequential)]
struct EVENT_RECORD
{
    public EVENT_HEADER EventHeader;
    public byte ProcessorNumber;
    public byte Alignment;
    public ushort LoggerId;
    public ushort ExtendedDataCount;
    public ushort UserDataLength;
    public IntPtr ExtendedData;
    public IntPtr UserData;
    public IntPtr UserContext;
}

[StructLayout(LayoutKind.Sequential)]
struct PROPERTY_DATA_DESCRIPTOR
{
    public ulong PropertyName;
    public uint ArrayIndex;
    public uint Reserved;
}

static unsafe class Layout
{
    /// <summary>The sizes the 64-bit Windows headers give. A mismatch means the helper would misread events, so it refuses to run.</summary>
    public static string? Check()
    {
        if (!Environment.Is64BitProcess) return "Install Tracker needs 64-bit Windows.";
        (string, int, int)[] sizes =
        [
            ("EVENT_TRACE_PROPERTIES", sizeof(EVENT_TRACE_PROPERTIES), 120),
            ("EVENT_TRACE", sizeof(EVENT_TRACE), 88),
            ("TRACE_LOGFILE_HEADER", sizeof(TRACE_LOGFILE_HEADER), 280),
            ("EVENT_TRACE_LOGFILEW", sizeof(EVENT_TRACE_LOGFILEW), 448),
            ("EVENT_HEADER", sizeof(EVENT_HEADER), 80),
            ("EVENT_RECORD", sizeof(EVENT_RECORD), 112),
            ("PROPERTY_DATA_DESCRIPTOR", sizeof(PROPERTY_DATA_DESCRIPTOR), 16),
        ];
        foreach (var (name, actual, expected) in sizes)
            if (actual != expected) return $"{name} is {actual} bytes, expected {expected}.";
        return null;
    }
}

static unsafe class Native
{
    public const uint WNODE_FLAG_TRACED_GUID = 0x00020000;
    public const uint EVENT_TRACE_REAL_TIME_MODE = 0x00000100;
    public const uint EVENT_TRACE_CONTROL_STOP = 1;
    public const uint EVENT_CONTROL_CODE_ENABLE_PROVIDER = 1;
    public const uint PROCESS_TRACE_MODE_REAL_TIME = 0x00000100;
    public const uint PROCESS_TRACE_MODE_EVENT_RECORD = 0x10000000;
    public const int ERROR_ALREADY_EXISTS = 183;
    public const uint MOVEFILE_DELAY_UNTIL_REBOOT = 0x4;
    public const ulong INVALID_PROCESSTRACE_HANDLE = ulong.MaxValue;

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    public static extern int StartTraceW(out ulong sessionHandle, string sessionName, byte* properties);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    public static extern int ControlTraceW(ulong sessionHandle, string? sessionName, byte* properties, uint controlCode);

    [DllImport("advapi32.dll")]
    public static extern int EnableTraceEx2(ulong sessionHandle, ref Guid providerId, uint controlCode, byte level, ulong matchAnyKeyword,
        ulong matchAllKeyword, uint timeout, IntPtr enableParameters);

    [DllImport("advapi32.dll")]
    public static extern ulong OpenTraceW(EVENT_TRACE_LOGFILEW* logfile);

    [DllImport("advapi32.dll")]
    public static extern int ProcessTrace(ulong* handleArray, uint handleCount, IntPtr startTime, IntPtr endTime);

    [DllImport("advapi32.dll")]
    public static extern int CloseTrace(ulong traceHandle);

    [DllImport("tdh.dll")]
    public static extern int TdhGetPropertySize(EVENT_RECORD* record, uint contextCount, IntPtr context, uint descriptorCount,
        PROPERTY_DATA_DESCRIPTOR* descriptors, out uint size);

    [DllImport("tdh.dll")]
    public static extern int TdhGetProperty(EVENT_RECORD* record, uint contextCount, IntPtr context, uint descriptorCount,
        PROPERTY_DATA_DESCRIPTOR* descriptors, uint bufferSize, byte* buffer);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern uint QueryDosDeviceW(string deviceName, char* targetPath, uint max);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool MoveFileExW(string existingFileName, string? newFileName, uint flags);
}

[UnmanagedFunctionPointer(CallingConvention.Winapi)]
unsafe delegate void EventRecordCallback(EVENT_RECORD* record);

/// <summary>Reads one property of an event by name through TDH (the manifest decides its layout).</summary>
static unsafe class Tdh
{
    static bool Raw(EVENT_RECORD* e, string name, Span<byte> into, out int length)
    {
        length = 0;
        fixed (char* n = name)
        {
            var d = new PROPERTY_DATA_DESCRIPTOR { PropertyName = (ulong)n, ArrayIndex = uint.MaxValue };
            if (Native.TdhGetPropertySize(e, 0, IntPtr.Zero, 1, &d, out var size) != 0 || size == 0 || size > into.Length) return false;
            fixed (byte* b = into)
                if (Native.TdhGetProperty(e, 0, IntPtr.Zero, 1, &d, size, b) != 0) return false;
            length = (int)size;
            return true;
        }
    }

    public static ulong? Num(EVENT_RECORD* e, string name)
    {
        Span<byte> b = stackalloc byte[16];
        if (!Raw(e, name, b, out var len)) return null;
        return len switch
        {
            1 => b[0],
            2 => BitConverter.ToUInt16(b),
            4 => BitConverter.ToUInt32(b),
            8 => BitConverter.ToUInt64(b),
            _ => null,
        };
    }

    /// <summary>A UTF-16 string property (kernel paths can be long: up to 64 KB).</summary>
    public static string? Str(EVENT_RECORD* e, string name)
    {
        var buf = System.Buffers.ArrayPool<byte>.Shared.Rent(65_536);
        try
        {
            if (!Raw(e, name, buf, out var len)) return null;
            var s = Encoding.Unicode.GetString(buf, 0, len - len % 2);
            var z = s.IndexOf('\0');
            return z >= 0 ? s[..z] : s;
        }
        finally { System.Buffers.ArrayPool<byte>.Shared.Return(buf); }
    }
}

/// <summary>
/// One real-time ETW session with the kernel process, file and registry providers. Events
/// arrive on a background thread. The session has a fixed name, so a session left by a helper
/// that was killed is stopped before a new one starts.
/// </summary>
sealed unsafe class EtwSession : IDisposable
{
    public const string SessionName = "CleanAnalog Install Tracer";
    const int NameBytes = 1024 * 2;

    public static readonly Guid ProcessProvider = new("22FB2CD6-0E7B-422B-A0C7-2FAD1FD0E716");
    public static readonly Guid FileProvider = new("EDD08927-9CC4-4E65-B970-C2560FB5C289");
    public static readonly Guid RegistryProvider = new("70EB4F03-C1DE-4F73-A051-33D13D5413BD");

    // Kernel-Process: WINEVENT_KEYWORD_PROCESS.
    const ulong ProcessKeywords = 0x10;
    // Kernel-File: CREATE (opens, for replaced files) | DELETE_PATH | RENAME_SETLINK_PATH | CREATE_NEW_FILE.
    const ulong FileKeywords = 0x80 | 0x400 | 0x800 | 0x1000;
    // Kernel-Registry: SetValueKey | DeleteValueKey | CreateKey | OpenKey | DeleteKey.
    const ulong RegistryKeywords = 0x100 | 0x200 | 0x1000 | 0x2000 | 0x4000;

    readonly int _size = sizeof(EVENT_TRACE_PROPERTIES) + NameBytes * 2;
    byte* _props;
    ulong _session;
    ulong _trace = Native.INVALID_PROCESSTRACE_HANDLE;
    Thread? _thread;
    readonly EventRecordCallback _callback;
    IntPtr _loggerName;

    public long Lost { get; private set; }

    EtwSession(EventRecordCallback callback)
    {
        _callback = callback;
        _props = (byte*)NativeMemory.AllocZeroed((nuint)_size);
    }

    void Fill()
    {
        NativeMemory.Clear(_props, (nuint)_size);
        var p = (EVENT_TRACE_PROPERTIES*)_props;
        p->Wnode.BufferSize = (uint)_size;
        p->Wnode.Flags = Native.WNODE_FLAG_TRACED_GUID;
        p->Wnode.ClientContext = 1; // QueryPerformanceCounter clock
        p->Wnode.Guid = Guid.NewGuid();
        p->BufferSize = 256; // KB
        p->MinimumBuffers = 64;
        p->MaximumBuffers = 256;
        p->LogFileMode = Native.EVENT_TRACE_REAL_TIME_MODE;
        p->FlushTimer = 1;
        p->LoggerNameOffset = (uint)sizeof(EVENT_TRACE_PROPERTIES);
        p->LogFileNameOffset = 0;
    }

    static void StopByName()
    {
        var size = sizeof(EVENT_TRACE_PROPERTIES) + NameBytes * 2;
        var props = (byte*)NativeMemory.AllocZeroed((nuint)size);
        try
        {
            var p = (EVENT_TRACE_PROPERTIES*)props;
            p->Wnode.BufferSize = (uint)size;
            p->LoggerNameOffset = (uint)sizeof(EVENT_TRACE_PROPERTIES);
            p->LogFileNameOffset = (uint)(sizeof(EVENT_TRACE_PROPERTIES) + NameBytes);
            Native.ControlTraceW(0, SessionName, props, Native.EVENT_TRACE_CONTROL_STOP);
        }
        finally { NativeMemory.Free(props); }
    }

    public static EtwSession Start(EventRecordCallback callback)
    {
        var s = new EtwSession(callback);
        try
        {
            s.Fill();
            var rc = Native.StartTraceW(out s._session, SessionName, s._props);
            if (rc == Native.ERROR_ALREADY_EXISTS)
            {
                StopByName();
                s.Fill();
                rc = Native.StartTraceW(out s._session, SessionName, s._props);
            }
            if (rc != 0) throw new Win32Exception(rc, "Could not start event tracing");
            s.Enable(ProcessProvider, ProcessKeywords);
            s.Enable(FileProvider, FileKeywords);
            s.Enable(RegistryProvider, RegistryKeywords);

            s._loggerName = Marshal.StringToHGlobalUni(SessionName);
            var log = new EVENT_TRACE_LOGFILEW
            {
                LoggerName = s._loggerName,
                ProcessTraceMode = Native.PROCESS_TRACE_MODE_REAL_TIME | Native.PROCESS_TRACE_MODE_EVENT_RECORD,
                EventRecordCallback = Marshal.GetFunctionPointerForDelegate(s._callback),
            };
            s._trace = Native.OpenTraceW(&log);
            if (s._trace == Native.INVALID_PROCESSTRACE_HANDLE) throw new Win32Exception(Marshal.GetLastPInvokeError(), "Could not open the trace");
            s._thread = new Thread(() =>
            {
                var h = s._trace;
                Native.ProcessTrace(&h, 1, IntPtr.Zero, IntPtr.Zero);
            }) { IsBackground = true, Name = "ETW consumer" };
            s._thread.Start();
            return s;
        }
        catch
        {
            s.Dispose();
            throw;
        }
    }

    void Enable(Guid provider, ulong keywords)
    {
        var g = provider;
        var rc = Native.EnableTraceEx2(_session, ref g, Native.EVENT_CONTROL_CODE_ENABLE_PROVIDER, 5, keywords, 0, 0, IntPtr.Zero);
        if (rc != 0) throw new Win32Exception(rc, "Could not enable provider " + provider);
    }

    /// <summary>Stops the session (ProcessTrace then returns) and records how many events were lost.</summary>
    public void Stop()
    {
        if (_props == null) return;
        if (_session != 0)
        {
            Fill();
            if (Native.ControlTraceW(_session, null, _props, Native.EVENT_TRACE_CONTROL_STOP) == 0)
            {
                var p = (EVENT_TRACE_PROPERTIES*)_props;
                Lost = p->EventsLost + p->RealTimeBuffersLost;
            }
            _session = 0;
        }
        _thread?.Join(TimeSpan.FromSeconds(5));
        if (_trace != Native.INVALID_PROCESSTRACE_HANDLE)
        {
            Native.CloseTrace(_trace);
            _trace = Native.INVALID_PROCESSTRACE_HANDLE;
        }
    }

    public void Dispose()
    {
        try { Stop(); } catch { }
        if (_loggerName != IntPtr.Zero) { Marshal.FreeHGlobal(_loggerName); _loggerName = IntPtr.Zero; }
        if (_props != null) { NativeMemory.Free(_props); _props = null; }
    }
}
