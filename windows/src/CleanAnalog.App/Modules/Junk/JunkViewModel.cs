using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Rules;
using CleanAnalog.Platform.Services;

namespace CleanAnalog.App.Modules.Junk;

/// <summary>System Junk (spec 5): rules from junk-rules.windows.json, Recycle Bin emptied through the shell.</summary>
public sealed class JunkViewModel : ReviewViewModel
{
    public static JunkViewModel Shared { get; } = new();

    public override string ModuleId => "junk";
    public override string Title => L.T("System Junk");
    public override string Subtitle => L.T("Caches, logs and temporary files that apps and Windows rebuild on their own.");
    public override string EmptyMessage => L.T("Finds caches, logs, temp files, developer caches, old updates and the Recycle Bin. Nothing is removed until you review it.");
    public override string NothingFoundText => L.T("No junk found.");

    /// <summary>Raised after every scan or cleanup; Overview and Smart Scan listen.</summary>
    public event Action<ScanResult>? Scanned;

    protected override Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct)
    {
        var scanner = new RuleScanner(S.Env, S.Policy, S.Processes, S.Sizer,
            [new IosBackupHandler(S.Sizer), new RecycleBinRuleHandler(S.BinEmptier)]);
        var rules = S.Rules.Rules.Where(r => r.Module == "junk");
        return Task.FromResult(scanner.Scan(rules, progress, ct));
    }

    protected override string GroupKeyOf(ScanItem item) =>
        S.Rules.Rules.FirstOrDefault(r => r.Id == item.CategoryId)?.GroupName ?? item.CategoryId;

    protected override (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample)
    {
        var info = S.Rules.GroupInfo(key);
        return (L.T(key), L.T(info?.Description ?? ""), Icons.For(info?.Symbol));
    }

    protected override void OnScanned(ScanResult result)
    {
        S.Badges.Set(ModuleId, result.Items.Count == 0 ? null : Fmt.Bytes(result.TotalBytes));
        Scanned?.Invoke(result);
    }

    /// <summary>Recycle Bin items are emptied by the shell, permanently; everything else goes to SafeRemover.</summary>
    protected override async Task<IReadOnlyList<ScanItem>> HandleSpecialAsync(IReadOnlyList<ScanItem> items, bool dryRun)
    {
        var bins = items.Where(i => i.Tag == "recycle-bin").ToList();
        if (bins.Count == 0) return items;
        long bytes = bins.Sum(b => b.SizeBytes);
        var errors = new List<OperationError>();
        if (!dryRun)
        {
            await Task.Run(() =>
            {
                foreach (var b in bins)
                {
                    try { S.BinEmptier.Empty(System.IO.Path.GetPathRoot(b.Path)!); }
                    catch (Exception ex) { errors.Add(new OperationError(b.Path, ex.Message)); SpecialFailed.Add(b); }
                }
            });
        }
        S.Journal.Append(new OperationRecord
        {
            Module = ModuleId, Mode = "delete", DryRun = dryRun, Succeeded = bins.Count - errors.Count, Failed = errors.Count,
            EstimatedBytes = bytes, Paths = bins.Select(b => b.Path).ToList(), Errors = errors, Title = "Empty Recycle Bin",
        });
        var rest = items.Except(bins).ToList();
        if (errors.Count > 0)
            S.Toasts.Error(L.F("Could not empty the Recycle Bin: {0}", errors[0].Message));
        else if (rest.Count == 0)
            S.Toasts.Show(dryRun ? L.F("Dry run: the Recycle Bin would be emptied, {0}. Nothing changed.", Fmt.Bytes(bytes)) : L.F("Emptied the Recycle Bin, {0}.", Fmt.Bytes(bytes)),
                dryRun ? L.T("Turn off dry run") : null, dryRun ? () => S.Navigation.Go("settings") : null);
        return rest;
    }
}
