using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Rules;
using CleanAnalog.Platform.Services;

namespace CleanAnalog.App.Modules.Junk;

/// <summary>System Junk as a Smart Scan area. The result also fills the System Junk screen.</summary>
public sealed class JunkSmartScan : ISmartScanSource
{
    public string ModuleId => "junk";
    public int Order => 10;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        var s = AppServices.Current;
        var scanner = new RuleScanner(s.Env, s.Policy, s.Processes, s.Sizer,
            [new IosBackupHandler(s.Sizer), new RecycleBinRuleHandler(s.BinEmptier)]);
        var result = scanner.Scan(s.Rules.Rules.Where(r => r.Module == "junk"), progress, ct);
        Ui.Post(() => JunkViewModel.Shared.LoadResult(result));
        var safe = result.Items.Where(i => i.Risk == Risk.Safe && i.SelectedByDefault && !i.RequiresAdmin).ToList();
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "System Junk",
            result.Items.Count == 0 ? L.T("No junk found.") : L.F("{0} of caches, logs and temporary files.", Fmt.Bytes(result.TotalBytes)),
            result.TotalBytes, result.Items.Count, safe);
    }, ct);
}
