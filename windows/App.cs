using System;
using System.ComponentModel;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using Forms = System.Windows.Forms;

namespace Lines;

internal static class App
{
    private const int ToggleHotKeyId = 1;
    private const string Shortcut = "Ctrl+Alt+P";

    [STAThread]
    private static void Main()
    {
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        using var messages = new HwndSource(new HwndSourceParameters("Lines shortcuts")
        {
            ParentWindow = new IntPtr(-3) // HWND_MESSAGE
        });

        uint modifiers = NativeMethods.ModControl | NativeMethods.ModAlt | NativeMethods.ModNoRepeat;
        if (!NativeMethods.RegisterHotKey(messages.Handle, ToggleHotKeyId, modifiers, (uint)Forms.Keys.P))
        {
            var error = new Win32Exception(Marshal.GetLastPInvokeError());
            MessageBox.Show($"{Shortcut} 단축키를 등록하지 못했습니다.\n{error.Message}",
                "Lines", MessageBoxButton.OK, MessageBoxImage.Error);
            return;
        }

        InkOverlay? overlay = null;
        try
        {
            using var menu = new Forms.ContextMenuStrip();
            using var tray = new Forms.NotifyIcon
            {
                Text = $"Lines · 필기 시작 ({Shortcut})",
                Icon = SystemIcons.Application,
                ContextMenuStrip = menu
            };
            var finish = menu.Items.Add("필기 마치기");
            finish.Enabled = false;
            finish.Click += (_, _) =>
            {
                overlay?.Dispose();
                overlay = null;
                finish.Enabled = false;
                tray.Text = $"Lines · 필기 시작 ({Shortcut})";
            };
            menu.Items.Add("Lines 종료", null, (_, _) => app.Shutdown());

            messages.AddHook((IntPtr window, int message, IntPtr wParam, IntPtr lParam, ref bool handled) =>
            {
                if (message != NativeMethods.WmHotKey || wParam.ToInt32() != ToggleHotKeyId)
                    return IntPtr.Zero;

                handled = true;
                try
                {
                    if (overlay == null)
                    {
                        overlay = new InkOverlay(Forms.Screen.FromPoint(Forms.Cursor.Position).Bounds);
                        finish.Enabled = true;
                    }
                    else
                    {
                        overlay.ToggleInput();
                    }

                    tray.Text = overlay.IsPaused
                        ? $"Lines · 필기 계속 ({Shortcut})"
                        : $"Lines · 필기 일시 정지 ({Shortcut})";
                }
                catch (Win32Exception error)
                {
                    MessageBox.Show($"필기 창을 전환하지 못했습니다.\n{error.Message}",
                        "Lines", MessageBoxButton.OK, MessageBoxImage.Error);
                }
                return IntPtr.Zero;
            });

            tray.Visible = true;
            app.Run();
        }
        finally
        {
            NativeMethods.UnregisterHotKey(messages.Handle, ToggleHotKeyId);
            overlay?.Dispose();
        }
    }
}
