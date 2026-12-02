using System;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using SkiaSharp;

namespace TypeLeast.Ui;

internal static class HubMotion
{
    private static readonly float[] BarHeights = [19, 37, 54, 35, 25];

    public static void RevealOnStartup(Grid layer)
    {
        if (!SystemParameters.ClientAreaAnimation || !layer.IsVisible) return;
        var clock = Stopwatch.StartNew();
        var bars = new SkiaSurface((canvas, width, height) =>
        {
            using var paint = new SKPaint { IsAntialias = true };
            for (var index = 0; index < BarHeights.Length; index++)
            {
                var progress = (float)Math.Clamp((clock.Elapsed.TotalMilliseconds - 25 - 48 * index) / 150, 0, 1);
                if (progress <= 0) continue;
                var spread = progress < .85f
                    ? .18f + .885f * (1 - MathF.Pow(1 - progress / .85f, 3))
                    : 1.065f - .065f * ((progress - .85f) / .15f);
                paint.Color = (index == 4 ? new SKColor(0x17, 0x46, 0xc8) : new SKColor(0x24, 0x21, 0x21))
                    .WithAlpha((byte)(255 * progress));
                var half = BarHeights[index] * spread / 2;
                var centerX = width / 2 + (index - 2) * 16;
                canvas.DrawRoundRect(centerX - 5, height / 2 - half, 10, half * 2, 5, 5, paint);
            }
        }) { Width = 112, Height = 100, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var cover = new Border { Background = Brushes.White, Child = bars, IsHitTestVisible = false };
        layer.Children.Add(cover);
        void Render(object? sender, EventArgs args)
        {
            var elapsed = clock.Elapsed.TotalMilliseconds;
            if (!layer.IsVisible || elapsed >= 600)
            {
                CompositionTarget.Rendering -= Render;
                layer.Children.Remove(cover);
                bars.Dispose();
                return;
            }
            bars.Redraw();
            if (elapsed > 440) cover.Opacity = 1 - (elapsed - 440) / 160;
        }
        CompositionTarget.Rendering += Render;
    }

    public static void RevealTheme(Grid layer, Action apply)
    {
        if (!SystemParameters.ClientAreaAnimation || !layer.IsVisible || layer.ActualWidth < 1 || layer.ActualHeight < 1)
        {
            apply();
            return;
        }
        var width = layer.ActualWidth;
        var height = layer.ActualHeight;
        var dpi = VisualTreeHelper.GetDpi(layer);
        var snapshot = new RenderTargetBitmap((int)Math.Ceiling(width * dpi.DpiScaleX), (int)Math.Ceiling(height * dpi.DpiScaleY),
            dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
        snapshot.Render(layer);
        snapshot.Freeze();
        var origin = Mouse.GetPosition(layer);
        if (!new Rect(0, 0, width, height).Contains(origin)) origin = new Point(width / 2, height / 2);
        var dx = Math.Max(origin.X, width - origin.X);
        var dy = Math.Max(origin.Y, height - origin.Y);
        var outer = Math.Sqrt(dx * dx + dy * dy) + 2;
        var hole = new EllipseGeometry(origin, 0, 0);
        var image = new Image
        {
            Source = snapshot,
            Stretch = Stretch.Fill,
            IsHitTestVisible = false,
            Clip = new CombinedGeometry(GeometryCombineMode.Exclude, new RectangleGeometry(new Rect(0, 0, width, height)), hole),
        };
        layer.Children.Add(image);
        apply();
        var animation = new DoubleAnimation(0, outer, TimeSpan.FromMilliseconds(360))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseInOut },
        };
        animation.Completed += (_, _) => layer.Children.Remove(image);
        hole.BeginAnimation(EllipseGeometry.RadiusXProperty, animation);
        hole.BeginAnimation(EllipseGeometry.RadiusYProperty, animation);
    }
}
