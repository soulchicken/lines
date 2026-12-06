using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows.Controls;
using System.Windows.Ink;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using DrawingRectangle = System.Drawing.Rectangle;

namespace Lines;

internal sealed class InkOverlay : IDisposable
{
    // A layered window needs nonzero alpha wherever it should receive a click.
    private static readonly Brush DrawingBackground = new SolidColorBrush(Color.FromArgb(1, 0, 0, 0));
    private readonly HwndSource source;
    private readonly Border surface;
    private readonly InkPresenter ink = new();
    private Stroke? currentStroke;

    public bool IsPaused { get; private set; }

    public InkOverlay(DrawingRectangle bounds)
    {
        surface = new Border
        {
            Background = DrawingBackground,
            Child = ink,
            Cursor = Cursors.Cross
        };
        surface.MouseLeftButtonDown += BeginStroke;
        surface.MouseMove += ContinueStroke;
        surface.MouseLeftButtonUp += (_, e) =>
        {
            if (currentStroke is { } stroke)
                AddPoint(stroke, e);
            FinishStroke();
        };
        surface.LostMouseCapture += (_, _) => FinishStroke();
        surface.MouseLeave += (_, _) => FinishStroke();

        // Keep the presentation focused even while the overlay receives pen input.
        source = new HwndSource(new HwndSourceParameters("Lines ink", bounds.Width, bounds.Height)
        {
            WindowStyle = NativeMethods.WsPopup,
            ExtendedWindowStyle = NativeMethods.WsExToolWindow | NativeMethods.WsExNoActivate,
            UsesPerPixelOpacity = true,
            PositionX = bounds.Left,
            PositionY = bounds.Top
        });
        source.AddHook(HandleWindowMessage);
        source.RootVisual = surface;
        if (!NativeMethods.SetWindowPos(source.Handle, new IntPtr(-1), bounds.Left, bounds.Top,
                bounds.Width, bounds.Height, NativeMethods.SwpNoActivate | NativeMethods.SwpShowWindow))
        {
            var error = new Win32Exception(Marshal.GetLastPInvokeError());
            source.Dispose();
            throw error;
        }
    }

    public void ToggleInput()
    {
        var handle = source.Handle;
        int style = NativeMethods.GetWindowLong(handle, NativeMethods.GwlExStyle);
        if (style == 0)
            throw new Win32Exception(Marshal.GetLastPInvokeError());

        bool pause = !IsPaused;
        int updated = pause ? style | NativeMethods.WsExTransparent : style & ~NativeMethods.WsExTransparent;
        if (NativeMethods.SetWindowLong(handle, NativeMethods.GwlExStyle, updated) == 0)
            throw new Win32Exception(Marshal.GetLastPInvokeError());

        IsPaused = pause;
        surface.Background = pause ? Brushes.Transparent : DrawingBackground;
        if (pause)
            FinishStroke();
    }

    public void Dispose() => source.Dispose();

    private static IntPtr HandleWindowMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (message != NativeMethods.WmMouseActivate)
            return IntPtr.Zero;

        handled = true;
        return new IntPtr(NativeMethods.MaNoActivate);
    }

    private void BeginStroke(object sender, MouseButtonEventArgs e)
    {
        if (IsPaused)
            return;

        var point = e.GetPosition(surface);
        currentStroke = new Stroke(new StylusPointCollection { new StylusPoint(point.X, point.Y) },
            new DrawingAttributes { Color = Colors.Red, Width = 4, Height = 4 });
        ink.Strokes.Add(currentStroke);
        surface.CaptureMouse();
        e.Handled = true;
    }

    private void ContinueStroke(object sender, MouseEventArgs e)
    {
        if (currentStroke is not { } stroke)
            return;

        if (e.LeftButton != MouseButtonState.Pressed)
        {
            FinishStroke();
            return;
        }

        AddPoint(stroke, e);
    }

    private void AddPoint(Stroke stroke, MouseEventArgs e)
    {
        var point = e.GetPosition(surface);
        var points = stroke.StylusPoints;
        var last = points[points.Count - 1];
        if (last.X != point.X || last.Y != point.Y)
            points.Add(new StylusPoint(point.X, point.Y));
    }

    private void FinishStroke()
    {
        currentStroke = null;
        if (surface.IsMouseCaptured)
            surface.ReleaseMouseCapture();
    }
}
