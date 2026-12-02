using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace TypeLeast.Ui;

/// <summary>
/// The TypeLeast look, built in code: warm light background, white cards with
/// soft borders, black primary buttons, quiet grey secondary text.
/// </summary>
internal static class Theme
{
    /// <summary>Inter for Latin text and Noto Sans SC for Chinese (both SIL OFL, embedded); characters
    /// outside the Chinese subset fall back to the system's Microsoft YaHei UI. WPF has no letter
    /// spacing, so the embedded copies are widened and renamed "TypeLeast …": +0.03 em per Latin
    /// character, +0.06 em per Chinese character.</summary>
    public static readonly FontFamily Font = new(new Uri("pack://application:,,,/TypeLeast;component/"),
        "./Fonts/#TypeLeast Inter, ./Fonts/#TypeLeast Noto Sans SC, Microsoft YaHei UI, Segoe UI");
    /// <summary>Titles from 20 px up: Inter Display (+0.01 em), tighter for large sizes, as iOS switches to its Display face.</summary>
    public static readonly FontFamily DisplayFont = new(new Uri("pack://application:,,,/TypeLeast;component/"),
        "./Fonts/#TypeLeast Inter Display, ./Fonts/#TypeLeast Noto Sans SC, Microsoft YaHei UI, Segoe UI");
    public static readonly FontFamily SerifFont = new(new Uri("pack://application:,,,/TypeLeast;component/"),
        "./Fonts/#Libre Caslon Text, Georgia");
    private const double DisplaySize = 20;

    static Theme()
    {
        // Every window, tooltip and menu starts from the app font; their contents inherit it.
        foreach (var type in new[] { typeof(Window), typeof(ToolTip), typeof(ContextMenu) })
            Control.FontFamilyProperty.OverrideMetadata(type, new FrameworkPropertyMetadata(Font, FrameworkPropertyMetadataOptions.Inherits));
    }
    private sealed class PaletteColor : System.ComponentModel.INotifyPropertyChanged
    {
        private Color value;
        public Color Value { get => value; set { this.value = value; PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(Value))); } }
        public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;
    }
    private static readonly System.Collections.Generic.Dictionary<SolidColorBrush, PaletteColor> Colors = new();
    private static SolidColorBrush Token(string value)
    {
        var color = new PaletteColor { Value = (Color)ColorConverter.ConvertFromString(value) };
        var brush = new SolidColorBrush();
        System.Windows.Data.BindingOperations.SetBinding(brush, SolidColorBrush.ColorProperty, new System.Windows.Data.Binding(nameof(PaletteColor.Value)) { Source = color });
        Colors.Add(brush, color); return brush;
    }
    public const double ControlRadius = 8, CardRadius = 12, HomeCardRadius = 20, PanelRadius = 24, CapsuleRadius = 999;
    public const double SidebarWidth = 210, PageInset = 24;
    public static readonly SolidColorBrush Background = Token("#FFFFFF"), Sidebar = Token("#F7F6F5"),
        Detail = Token("#FBFAF9"), CardFill = Token("#F2F1F0"), Line = Token("#26777777"),
        Ink = Token("#111111"), InkInverse = Token("#FFFFFF"), Grey = Token("#BF111111"),
        Tertiary = Token("#8C111111"), Accent = Token("#1746C8"), Style = Accent, Success = Token("#008770"),
        Warning = Token("#EA4D00"), Selected = Token("#1C60574E"), Pill = Token("#E61C1B1B"),
        HomeWindow = Token("#F6F6F7"), HomeSidebar = Token("#F0F0F2"), HomePanel = Token("#F7F6F5"),
        HomeTile = Token("#F9F9F8"), HomeTileEdge = Token("#F6F6F7"), HomeInk = Token("#26262D"),
        HomeLabel = Token("#656570"), HomeMetricBorder = Token("#E9E9EE"), HomeDot = Token("#D7D7DF"),
        HomeSelection = Token("#E6E6EB"), HeatEmpty = Token("#E8E8E8"), HeatBorder = Token("#D6D6E0"),
        HeatLow = Token("#ECF0FE"), HeatMedium = Token("#C6D2FC"), HeatHigh = Token("#A0B4FB"), HeatPeak = Token("#1746C8");
    private static bool initialized;

    public static bool IsDark { get; private set; }

    public static bool ResolveDark(string appearance)
    {
        if (appearance != "system") return appearance == "dark";
        try
        {
            return Microsoft.Win32.Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                "AppsUseLightTheme", 1) is int value && value == 0;
        }
        catch (Exception) { return false; }
    }

    public static RadialGradientBrush HomeTileSurface()
    {
        var brush = new RadialGradientBrush
        {
            Center = new Point(.52, .33), GradientOrigin = new Point(.52, .33),
            RadiusX = .65, RadiusY = .83, ColorInterpolationMode = ColorInterpolationMode.SRgbLinearInterpolation,
        };
        AddStop(HomeTile, .35);
        AddStop(HomeTileEdge, 1);
        return brush;

        void AddStop(SolidColorBrush source, double offset)
        {
            var stop = new GradientStop(source.Color, offset);
            System.Windows.Data.BindingOperations.SetBinding(stop, GradientStop.ColorProperty,
                new System.Windows.Data.Binding(nameof(SolidColorBrush.Color)) { Source = source });
            brush.GradientStops.Add(stop);
        }
    }

    public static void Apply(string appearance)
    {
        var dark = ResolveDark(appearance);
        if (initialized && dark == IsDark) return;
        initialized = true;
        IsDark = dark;
        foreach (var (token, light, night) in new[]
        {
            (Background, "#FFFFFF", "#242121"), (Sidebar, "#F7F6F5", "#1D1A1A"), (Detail, "#FBFAF9", "#1F1C1C"),
            (CardFill, "#F2F1F0", "#3C3B3B"), (Line, "#26777777", "#1AF2F1F0"),
            (Ink, "#111111", "#F2F1F0"), (InkInverse, "#FFFFFF", "#242121"),
            (Grey, "#BF111111", "#BFF2F1F0"), (Tertiary, "#8C111111", "#8CF2F1F0"),
            (Accent, "#1746C8", "#4F7BFF"), (Success, "#008770", "#00957C"), (Warning, "#EA4D00", "#FF5B00"),
            (Selected, "#1C60574E", "#21D8CFC4"), (HomeWindow, "#F6F6F7", "#242121"),
            (HomeSidebar, "#F0F0F2", "#1D1A1A"), (HomePanel, "#F7F6F5", "#1D1A1A"),
            (HomeTile, "#F9F9F8", "#3C3B3B"), (HomeTileEdge, "#F6F6F7", "#3C3B3B"),
            (HomeInk, "#26262D", "#F2F1F0"), (HomeLabel, "#656570", "#B6B2B2"),
            (HomeMetricBorder, "#E9E9EE", "#16F2F1F0"), (HomeDot, "#D7D7DF", "#444040"),
            (HomeSelection, "#E6E6EB", "#21D8CFC4"), (HeatEmpty, "#E8E8E8", "#2C2B2B"),
            (HeatBorder, "#D6D6E0", "#1AF2F1F0"), (HeatLow, "#ECF0FE", "#26304F"),
            (HeatMedium, "#C6D2FC", "#34458A"), (HeatHigh, "#A0B4FB", "#4A63C9"),
            (HeatPeak, "#1746C8", "#6E8BF5"),
        })
            Colors[token].Value = (Color)ColorConverter.ConvertFromString(dark ? night : light);
        if (Application.Current is { } app)
        {
            app.Resources["TL.Ink"] = Ink; app.Resources["TL.Card"] = CardFill; app.Resources["TL.Line"] = Line;
            app.Resources["TL.Success"] = Success; app.Resources["TL.Tertiary"] = Tertiary; app.Resources["TL.Grey"] = Grey;
            app.Resources["TL.Background"] = Background; app.Resources["TL.Selected"] = Selected;
            if (app.Resources[typeof(System.Windows.Controls.Primitives.ScrollBar)] is null && ScrollBarStyle() is { } bar)
                app.Resources[typeof(System.Windows.Controls.Primitives.ScrollBar)] = bar;
            foreach (var type in new[] { typeof(TextBox), typeof(PasswordBox), typeof(ComboBox), typeof(ComboBoxItem), typeof(CheckBox) })
            {
                var style = new Style(type);
                style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("TL.Ink"))); style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension(type == typeof(TextBox) || type == typeof(PasswordBox) || type == typeof(ComboBox) ? "TL.Background" : "TL.Card")));
                style.Setters.Add(new Setter(Control.BorderBrushProperty, new DynamicResourceExtension("TL.Line")));
                if (type == typeof(ComboBox)) style.Setters.Add(new Setter(Control.TemplateProperty, ComboTemplate()));
                if (FieldTemplate(type) is { } template) style.Setters.Add(new Setter(Control.TemplateProperty, template));
                app.Resources[type] = style;
            }
            app.Resources[SystemColors.WindowBrushKey] = CardFill; app.Resources[SystemColors.WindowTextBrushKey] = Ink;
            app.Resources[SystemColors.ControlBrushKey] = CardFill; app.Resources[SystemColors.ControlTextBrushKey] = Ink;
            app.Resources[SystemColors.HighlightBrushKey] = Selected; app.Resources[SystemColors.HighlightTextBrushKey] = Ink;
        }
    }

    public static SolidColorBrush Hex(string hex)
    {
        var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
        brush.Freeze();
        return brush;
    }

    /// <summary>Rounded text and password fields (8 px corners; the border darkens on hover and focus), and
    /// rounded rows in drop-down lists. Null (the system look stays) if the markup cannot be loaded.</summary>
    private static ControlTemplate? FieldTemplate(Type type)
    {
        const string ns = "xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\"";
        const string triggers = """
  <ControlTemplate.Triggers>
    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource TL.Tertiary}"/></Trigger>
    <Trigger Property="IsKeyboardFocusWithin" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource TL.Ink}"/></Trigger>
    <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Box" Property="Opacity" Value="0.5"/></Trigger>
  </ControlTemplate.Triggers>
""";
        string? xaml = type == typeof(TextBox) ? $"""
<ControlTemplate {ns} TargetType="TextBox">
  <Border x:Name="Box" CornerRadius="8" Background="{"{"}TemplateBinding Background{"}"}" BorderBrush="{"{"}TemplateBinding BorderBrush{"}"}" BorderThickness="{"{"}TemplateBinding BorderThickness{"}"}" SnapsToDevicePixels="True">
    <ScrollViewer x:Name="PART_ContentHost" Focusable="False" HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="{"{"}TemplateBinding ScrollViewer.VerticalScrollBarVisibility{"}"}"/>
  </Border>
{triggers}</ControlTemplate>
"""
            : type == typeof(PasswordBox) ? $"""
<ControlTemplate {ns} TargetType="PasswordBox">
  <Border x:Name="Box" CornerRadius="8" Background="{"{"}TemplateBinding Background{"}"}" BorderBrush="{"{"}TemplateBinding BorderBrush{"}"}" BorderThickness="{"{"}TemplateBinding BorderThickness{"}"}" SnapsToDevicePixels="True">
    <ScrollViewer x:Name="PART_ContentHost" Focusable="False" HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Hidden"/>
  </Border>
{triggers}</ControlTemplate>
"""
            : type == typeof(ComboBoxItem) ? $"""
<ControlTemplate {ns} TargetType="ComboBoxItem">
  <Border x:Name="Row" CornerRadius="6" Margin="0,1" Padding="8,5" Background="Transparent">
    <ContentPresenter/>
  </Border>
  <ControlTemplate.Triggers>
    <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Row" Property="Background" Value="{"{"}DynamicResource TL.Selected{"}"}"/></Trigger>
    <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/></Trigger>
    <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Row" Property="Opacity" Value="0.4"/></Trigger>
  </ControlTemplate.Triggers>
</ControlTemplate>
"""
            : null;
        if (xaml is null) return null;
        try { return (ControlTemplate)System.Windows.Markup.XamlReader.Parse(xaml); }
        catch (Exception) { Log.Write("theme.field.fail", type.Name); return null; }
    }

    /// <summary>A thin rounded scrollbar in the palette: no arrow buttons, transparent track, darker while dragged.
    /// Null (the system scrollbar stays) if the markup cannot be loaded.</summary>
    internal static Style? ScrollBarStyle()
    {
        const string xaml = """
<Style xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="ScrollBar">
  <Style.Resources>
    <Style x:Key="TL.Page" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <ControlTemplate x:Key="TL.Thumb" TargetType="Thumb">
      <Border x:Name="Bar" CornerRadius="3" Margin="2" Background="{DynamicResource TL.Tertiary}" Opacity="0.75"/>
      <ControlTemplate.Triggers>
        <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bar" Property="Opacity" Value="1"/></Trigger>
        <Trigger Property="IsDragging" Value="True"><Setter TargetName="Bar" Property="Background" Value="{DynamicResource TL.Grey}"/><Setter TargetName="Bar" Property="Opacity" Value="1"/></Trigger>
      </ControlTemplate.Triggers>
    </ControlTemplate>
  </Style.Resources>
  <Setter Property="Background" Value="Transparent"/>
  <Setter Property="Width" Value="10"/>
  <Setter Property="MinWidth" Value="10"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ScrollBar">
        <Grid Background="Transparent" SnapsToDevicePixels="True">
          <Track x:Name="PART_Track" IsDirectionReversed="True">
            <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource TL.Page}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource TL.Page}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
            <Track.Thumb><Thumb Template="{StaticResource TL.Thumb}"/></Track.Thumb>
          </Track>
        </Grid>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
  <Style.Triggers>
    <Trigger Property="Orientation" Value="Horizontal">
      <Setter Property="Width" Value="Auto"/>
      <Setter Property="MinWidth" Value="0"/>
      <Setter Property="Height" Value="10"/>
      <Setter Property="MinHeight" Value="10"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent" SnapsToDevicePixels="True">
              <Track x:Name="PART_Track" IsDirectionReversed="False">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource TL.Page}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource TL.Page}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
                <Track.Thumb><Thumb Template="{StaticResource TL.Thumb}"/></Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Trigger>
  </Style.Triggers>
</Style>
""";
        try { return (Style)System.Windows.Markup.XamlReader.Parse(xaml); }
        catch (System.Exception) { Log.Write("theme.scrollbar.fail"); return null; }
    }

    private static ControlTemplate ComboTemplate()
    {
        var template = new ControlTemplate(typeof(ComboBox));
        var grid = new FrameworkElementFactory(typeof(Grid));
        var toggle = new FrameworkElementFactory(typeof(System.Windows.Controls.Primitives.ToggleButton));
        toggle.SetValue(UIElement.FocusableProperty, false);
        toggle.SetBinding(System.Windows.Controls.Primitives.ToggleButton.IsCheckedProperty,
            new System.Windows.Data.Binding("IsDropDownOpen") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent, Mode = System.Windows.Data.BindingMode.TwoWay });
        toggle.SetBinding(Control.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        toggle.SetBinding(Control.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var buttonTemplate = new ControlTemplate(typeof(System.Windows.Controls.Primitives.ToggleButton));
        var border = new FrameworkElementFactory(typeof(Border)); border.SetValue(Border.CornerRadiusProperty, new CornerRadius(8));
        border.SetValue(Border.BorderThicknessProperty, new Thickness(1)); border.SetValue(Border.PaddingProperty, new Thickness(8, 5, 8, 5));
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.SetBinding(Border.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var dock = new FrameworkElementFactory(typeof(DockPanel));
        var arrow = new FrameworkElementFactory(typeof(TextBlock)); arrow.SetValue(TextBlock.TextProperty, "⌄"); arrow.SetValue(DockPanel.DockProperty, Dock.Right); arrow.SetValue(FrameworkElement.MarginProperty, new Thickness(8, 0, 0, 0));
        dock.AppendChild(arrow);
        var presenter = new FrameworkElementFactory(typeof(ContentPresenter)); presenter.SetBinding(ContentPresenter.ContentProperty,
            new System.Windows.Data.Binding("SelectionBoxItem") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.FindAncestor, typeof(ComboBox), 1) });
        dock.AppendChild(presenter); border.AppendChild(dock); buttonTemplate.VisualTree = border; toggle.SetValue(Control.TemplateProperty, buttonTemplate);
        grid.AppendChild(toggle);
        var popup = new FrameworkElementFactory(typeof(System.Windows.Controls.Primitives.Popup)); popup.Name = "PART_Popup";
        popup.SetValue(System.Windows.Controls.Primitives.Popup.PlacementProperty, System.Windows.Controls.Primitives.PlacementMode.Bottom);
        popup.SetValue(System.Windows.Controls.Primitives.Popup.AllowsTransparencyProperty, true);
        popup.SetBinding(System.Windows.Controls.Primitives.Popup.IsOpenProperty, new System.Windows.Data.Binding("IsDropDownOpen") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var popupBorder = new FrameworkElementFactory(typeof(Border)); popupBorder.SetResourceReference(Border.BackgroundProperty, "TL.Background"); popupBorder.SetResourceReference(Border.BorderBrushProperty, "TL.Line");
        popupBorder.SetValue(Border.BorderThicknessProperty, new Thickness(1)); popupBorder.SetValue(FrameworkElement.MaxHeightProperty, 320.0);
        popupBorder.SetValue(Border.CornerRadiusProperty, new CornerRadius(10)); popupBorder.SetValue(Border.PaddingProperty, new Thickness(4));
        popupBorder.SetValue(FrameworkElement.MarginProperty, new Thickness(0, 4, 0, 0));
        popupBorder.SetBinding(FrameworkElement.MinWidthProperty, new System.Windows.Data.Binding("ActualWidth") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var scroll = new FrameworkElementFactory(typeof(ScrollViewer)); scroll.SetValue(ScrollViewer.VerticalScrollBarVisibilityProperty, ScrollBarVisibility.Auto);
        scroll.AppendChild(new FrameworkElementFactory(typeof(ItemsPresenter))); popupBorder.AppendChild(scroll); popup.AppendChild(popupBorder); grid.AppendChild(popup);
        template.VisualTree = grid; return template;
    }

    public static TextBlock Text(string text, double size = 13, Brush? color = null, bool bold = false, bool wrap = true)
    {
        var block = new TextBlock
        {
            Text = text,
            FontFamily = size >= DisplaySize ? DisplayFont : Font,
            FontSize = size,
            Foreground = color ?? Ink,
            FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
            TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis,
        };
        // Text that can wrap gets 1.5× line height, so notes and descriptions are not cramped.
        if (wrap) { block.LineHeight = Math.Round(size * 1.5); block.LineStackingStrategy = LineStackingStrategy.BlockLineHeight; }
        // Large text is mostly titles and statistics: equal-width digits keep numbers from shifting.
        if (size >= DisplaySize) System.Windows.Documents.Typography.SetNumeralAlignment(block, FontNumeralAlignment.Tabular);
        return block;
    }

    public static System.Windows.Controls.Border Card(UIElement child, double padding = 18)
    {
        return new System.Windows.Controls.Border
        {
            Background = CardFill,
            BorderBrush = Line,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(padding),
            Child = child,
            Margin = new Thickness(0, 0, 0, 14),
        };
    }

    public static StackPanel Stack(double spacing, params UIElement[] children)
    {
        var panel = new StackPanel();
        for (var i = 0; i < children.Length; i++)
        {
            if (children[i] is FrameworkElement fe && i > 0) fe.Margin = new Thickness(fe.Margin.Left, spacing, fe.Margin.Right, fe.Margin.Bottom);
            panel.Children.Add(children[i]);
        }
        return panel;
    }

    public static WrapPanel Row(double spacing, params UIElement[] children)
    {
        var panel = new WrapPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        for (var i = 0; i < children.Length; i++)
        {
            if (children[i] is FrameworkElement fe && i > 0) fe.Margin = new Thickness(spacing, fe.Margin.Top, fe.Margin.Right, fe.Margin.Bottom);
            panel.Children.Add(children[i]);
        }
        return panel;
    }

    public static Button Primary(string text, Action onClick) => MakeButton(text, Ink, InkInverse, Ink, onClick);
    public static Button Secondary(string text, Action onClick) => MakeButton(text, CardFill, Ink, Line, onClick);

    private static Button MakeButton(string text, Brush background, Brush foreground, Brush border, Action onClick)
    {
        var template = new ControlTemplate(typeof(Button));
        var chrome = new FrameworkElementFactory(typeof(System.Windows.Controls.Border));
        chrome.SetValue(System.Windows.Controls.Border.CornerRadiusProperty, new CornerRadius(ControlRadius));
        chrome.SetBinding(System.Windows.Controls.Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        chrome.SetBinding(System.Windows.Controls.Border.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        chrome.SetValue(System.Windows.Controls.Border.BorderThicknessProperty, new Thickness(1));
        chrome.SetValue(System.Windows.Controls.Border.PaddingProperty, new Thickness(14, 6, 14, 6));
        var content = new FrameworkElementFactory(typeof(ContentPresenter));
        content.SetBinding(ContentPresenter.HorizontalAlignmentProperty, new System.Windows.Data.Binding("HorizontalContentAlignment") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        content.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
        chrome.AppendChild(content);
        template.VisualTree = chrome;

        var button = new Button
        {
            Content = text,
            Template = template,
            Background = background,
            Foreground = foreground,
            BorderBrush = border,
            FontFamily = Font,
            FontSize = 13,
            FontWeight = FontWeights.Medium,
            Cursor = Cursors.Hand,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Left,
        };
        button.Click += (_, _) => onClick();
        button.MouseEnter += (_, _) => button.Opacity = 0.82;
        button.MouseLeave += (_, _) => button.Opacity = button.IsEnabled ? 1 : 0.45;
        button.IsEnabledChanged += (_, _) => button.Opacity = button.IsEnabled ? 1 : 0.45;
        return button;
    }

    public static TextBox Input(string text, double width, string? tooltip = null)
    {
        return new TextBox
        {
            Text = text,
            Width = width,
            FontFamily = Font,
            FontSize = 13,
            Padding = new Thickness(8, 5, 8, 5),
            BorderBrush = Line, Background = Background, Foreground = Ink,
            VerticalContentAlignment = VerticalAlignment.Center,
            ToolTip = tooltip,
        };
    }

    public static ComboBox Choice(double width)
    {
        return new ComboBox { Background = Background, Foreground = Ink, BorderBrush = Line, Width = width, FontFamily = Font, FontSize = 13, Padding = new Thickness(6, 4, 6, 4) };
    }

    /// <summary>A settings line: title and detail on the left, controls on the right.</summary>
    public static Grid SettingRow(string title, TextBlock? detail, UIElement? trailing)
    {
        var grid = new Grid { Margin = new Thickness(0, 6, 0, 6) };
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var left = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 16, 0) };
        left.Children.Add(Text(title, 13.5, bold: true));
        if (detail is not null && detail.Text.Length > 0)
        {
            detail.Margin = new Thickness(0, 2, 0, 0);
            left.Children.Add(detail);
        }
        grid.Children.Add(left);
        if (trailing is not null)
        {
            Grid.SetColumn(trailing, 1);
            grid.Children.Add(trailing);
            System.Windows.Automation.AutomationProperties.SetName(trailing, title);
            grid.SizeChanged += (_, _) => {
                // Control on the right, as on the Mac, while the title and note keep at least 260 px;
                // below that (a narrow window, a wide control) the control goes under the text.
                var stack = grid.ActualWidth - trailing.DesiredSize.Width - 16 < 260;
                if (trailing is FrameworkElement bound) bound.MaxWidth = System.Math.Max(120, grid.ActualWidth);
                Grid.SetColumn(trailing, stack ? 0 : 1);
                Grid.SetRow(trailing, stack ? 1 : 0);
                grid.ColumnDefinitions[1].Width = stack ? new GridLength(0) : GridLength.Auto;
                if (trailing is FrameworkElement element) {
                    element.HorizontalAlignment = stack ? HorizontalAlignment.Left : HorizontalAlignment.Right;
                    element.VerticalAlignment = stack ? VerticalAlignment.Top : VerticalAlignment.Center;
                    element.Margin = stack ? new Thickness(0, 6, 0, 0) : new Thickness(0);
                }
            };
        }
        return grid;
    }

    public static CheckBox Toggle(bool enabled, System.Action<bool> changed)
    {
        var toggle = new CheckBox { IsChecked = enabled, Width = 42, Height = 24, VerticalAlignment = VerticalAlignment.Center };
        var template = new ControlTemplate(typeof(CheckBox));
        var track = new FrameworkElementFactory(typeof(Border)); track.Name = "Track";
        track.SetValue(Border.CornerRadiusProperty, new CornerRadius(12)); track.SetResourceReference(Border.BackgroundProperty, "TL.Tertiary");
        var knob = new FrameworkElementFactory(typeof(Border)); knob.Name = "Knob";
        knob.SetValue(Border.CornerRadiusProperty, new CornerRadius(10)); knob.SetValue(Border.BackgroundProperty, Brushes.White);
        knob.SetValue(FrameworkElement.WidthProperty, 18.0); knob.SetValue(FrameworkElement.HeightProperty, 18.0);
        knob.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Left); knob.SetValue(FrameworkElement.MarginProperty, new Thickness(3));
        track.AppendChild(knob); template.VisualTree = track;
        var on = new Trigger { Property = System.Windows.Controls.Primitives.ToggleButton.IsCheckedProperty, Value = true };
        on.Setters.Add(new Setter(Border.BackgroundProperty, new DynamicResourceExtension("TL.Success"), "Track"));
        on.Setters.Add(new Setter(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Right, "Knob")); template.Triggers.Add(on);
        toggle.Template = template; toggle.Click += (_, _) => changed(toggle.IsChecked == true); return toggle;
    }
    public static UIElement Keycaps(string label)
    {
        var row = new WrapPanel();
        foreach (var key in label.Split('+')) row.Children.Add(new Border { Background = Background, BorderBrush = Line, BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(7), Padding = new Thickness(8, 4, 8, 4), Margin = new Thickness(0, 0, 4, 0), Child = Text(key.Trim(), 12, bold: true) });
        return row;
    }

    /// <summary>A rounded choice button (settings tabs, cleanup modes); SetPillSelected marks the chosen one.</summary>
    /// <summary>A small coloured label, like the Mac Badge: the text in the colour on a light tint of it.</summary>
    public static Border Badge(string text, SolidColorBrush tint)
    {
        var fill = new SolidColorBrush { Opacity = 0.12 };
        System.Windows.Data.BindingOperations.SetBinding(fill, SolidColorBrush.ColorProperty, new System.Windows.Data.Binding(nameof(SolidColorBrush.Color)) { Source = tint });
        return new Border { Background = fill, CornerRadius = new CornerRadius(8), Padding = new Thickness(7, 1, 7, 2),
            VerticalAlignment = VerticalAlignment.Center, Child = Text(text, 11, tint, bold: true, wrap: false) };
    }

    public static Button PillButton(string text, Action onClick)
    {
        var button = new Button
        {
            Content = text, FontFamily = Font, FontSize = 13, Padding = new Thickness(14, 6, 14, 6), Margin = new Thickness(0, 0, 6, 6),
            Cursor = Cursors.Hand, BorderThickness = new Thickness(0), Background = CardFill, Foreground = Ink,
        };
        var template = new ControlTemplate(typeof(Button));
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(15));
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.SetBinding(Border.PaddingProperty, new System.Windows.Data.Binding("Padding") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var presenter = new FrameworkElementFactory(typeof(ContentPresenter));
        presenter.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        border.AppendChild(presenter);
        template.VisualTree = border;
        button.Template = template;
        button.Click += (_, _) => onClick();
        return button;
    }

    public static void SetPillSelected(Button button, bool selected)
    {
        button.Background = selected ? Ink : CardFill;
        button.Foreground = selected ? InkInverse : Ink;
        button.FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal;
    }

    public static TextBlock SectionTitle(string text) =>
        new() { Text = text, FontFamily = Font, FontSize = 12, Foreground = Grey, FontWeight = FontWeights.SemiBold, Margin = new Thickness(2, 6, 0, 8) };

    /// <summary>A check mark (done) or an empty circle.</summary>
    public static TextBlock Check(bool done) =>
        new() { Text = done ? "✔" : "○", FontSize = 15, Foreground = done ? Success : Tertiary, Width = 22, VerticalAlignment = VerticalAlignment.Center };
}
