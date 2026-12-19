using System.Reflection;
using System.Windows;

namespace CleanAnalog.App.Services;

/// <summary>
/// Code that must run at app start (tray icon, background sampler, scheduled cleanup check).
/// Implement it anywhere in the app; it is found by reflection, so modules need not edit App.xaml.cs.
/// </summary>
public interface IStartupHook
{
    /// <summary>Lower runs first.</summary>
    int Order => 0;
    void OnStartup(StartupEventArgs e);
}

public static class StartupHooks
{
    public static void RunAll(StartupEventArgs e)
    {
        var hooks = typeof(StartupHooks).Assembly.GetTypes()
            .Where(t => !t.IsAbstract && typeof(IStartupHook).IsAssignableFrom(t))
            .Select(t => (IStartupHook)Activator.CreateInstance(t)!)
            .OrderBy(h => h.Order);
        foreach (var h in hooks)
        {
            try { h.OnStartup(e); } catch (Exception ex) { System.Diagnostics.Debug.WriteLine(ex); }
        }
    }
}
