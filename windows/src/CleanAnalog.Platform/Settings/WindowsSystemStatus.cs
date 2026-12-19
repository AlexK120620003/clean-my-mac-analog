using CleanAnalog.Core.Settings;
using CleanAnalog.Platform.Services;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Settings;

/// <summary>Reads (never writes) elevation and the per-user toast switch.</summary>
public sealed class WindowsSystemStatus : ISystemStatus
{
    public bool IsElevated
    {
        get { try { return PlatformPaths.IsElevated(); } catch { return false; } }
    }

    public bool? NotificationsAllowed
    {
        get
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\PushNotifications");
                return key?.GetValue("ToastEnabled") is int v ? v != 0 : true;
            }
            catch { return null; }
        }
    }
}
