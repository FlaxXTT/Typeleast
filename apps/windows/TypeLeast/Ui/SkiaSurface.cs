using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using SkiaSharp;
using SkiaSharp.Views.WPF;

namespace TypeLeast.Ui;

/// <summary>A DPI-aware Skia canvas with a raster fallback for systems without an OpenGL context.</summary>
internal sealed class SkiaSurface : ContentControl, IDisposable
{
    private readonly Action<SKCanvas, float, float> draw;
    private SKGLElement? accelerated;
    private SKElement? raster;

    public SkiaSurface(Action<SKCanvas, float, float> draw, bool allowAcceleration = true)
    {
        this.draw = draw;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalContentAlignment = VerticalAlignment.Stretch;
        if (allowAcceleration && (RenderCapability.Tier >> 16) > 0)
        {
            try
            {
                var element = new SKGLElement();
                accelerated = element;
                element.PaintSurface += (_, args) => Paint(args.Surface.Canvas, args.BackendRenderTarget.Width, args.BackendRenderTarget.Height);
                Content = element;
                return;
            }
            catch (Exception e) when (e is InvalidOperationException or NotSupportedException or OpenTK.Windowing.GraphicsLibraryFramework.GLFWException)
            {
                accelerated?.Dispose();
                accelerated = null;
            }
        }
        raster = new SKElement();
        raster.PaintSurface += (_, args) => Paint(args.Surface.Canvas, args.Info.Width, args.Info.Height);
        Content = raster;
    }

    public void Redraw()
    {
        accelerated?.InvalidateVisual();
        raster?.InvalidateVisual();
    }

    private void Paint(SKCanvas canvas, int pixelsWide, int pixelsHigh)
    {
        canvas.Clear(SKColors.Transparent);
        if (ActualWidth <= 0 || ActualHeight <= 0 || pixelsWide <= 0 || pixelsHigh <= 0) return;
        canvas.Save();
        try
        {
            canvas.Scale((float)(pixelsWide / ActualWidth), (float)(pixelsHigh / ActualHeight));
            draw(canvas, (float)ActualWidth, (float)ActualHeight);
        }
        finally { canvas.Restore(); }
    }

    public void Dispose()
    {
        Content = null;
        accelerated?.Dispose();
        accelerated = null;
        raster = null;
    }
}
