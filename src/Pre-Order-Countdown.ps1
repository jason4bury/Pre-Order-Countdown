<#
.SYNOPSIS
    Pre-order Countdown - Everything you've pre-ordered, and how many days until each one comes out.

.DESCRIPTION
    PowerShell/WPF tool for counting down the days to things you've pre-ordered.

    Keeps a list of what you've pre-ordered (games, films, music, books, gadgets and anything else),
    with the release date, the shop, the order number, the price and whether it's paid for.
    The list counts down the days to each one, says when a release date has moved, and warns you
    when something is out soon, or when its day has passed and it hasn't turned up.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Pre-order Countdown v<version>\" release folders, their zips and
                                        "Pre-order Countdown.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\Pre-order Countdown

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Pre-order Countdown v<version>".
$script:AppName     = 'Pre-order Countdown'
$script:AppVersion  = '1.04'
$script:Description = "PowerShell/WPF tool for counting down the days to things you've pre-ordered"
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Pre-Order-Countdown'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Pre-Order-Countdown'   # taskbar ID; the shortcut made by New-PreorderCountdownShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Pre-order Countdown v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own, so data kept there would be left behind by the next
       version). POC_DATA_DIR overrides it (for tests). #>
    if ($env:POC_DATA_DIR) { return $env:POC_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:ItemsPath    = Join-Path $script:DataDir 'orders.json'
$script:BackupsDir   = Join-Path $script:DataDir 'Backups'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.IO.Compression, System.IO.Compression.FileSystem

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look     = 'Light'    # Light, Dark or System
        WarnDays = '7'        # days before a release date to warn
        Window   = ''         # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows), used from the next start.
#  The colour is fixed: it's chosen when the app is built, not in Settings.
#  The light and dark shades are worked out from it. (POC_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # deliberate: the Windows light/dark setting cannot be read, so the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#2F5DBA'   # Royal blue, picked by Jason 2026-12-14
if ($env:POC_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:POC_PREVIEW_ACCENT }
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#121418' 0.45); Hover = (Get-Mix $script:AccentColour '#121418' 0.22); Band = (Get-Mix $script:AccentColour '#121418' 0.16) }
} else {
    @{ Accent = $script:AccentColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#868C99'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('PocDwm' -as [type])) { Add-Type -Namespace '' -Name 'PocDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][PocDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Pre-Order-Countdown.ico'

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes (ClearBox has
# its own clear button), tick boxes, round choice buttons, drop-down lists, list rows, menus and the calendar.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="32"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="0,4,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
              <Button.Template><ControlTemplate TargetType="Button">
                <Border x:Name="C" Background="Transparent" CornerRadius="4"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
              </ControlTemplate></Button.Template>
            </Button>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="Text" Value=""><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsReadOnly" Value="True"><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Accent}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style x:Key="MiniList" TargetType="ListBox">
      <Setter Property="BorderThickness" Value="1"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="Background" Value="{Field}"/><Setter Property="Padding" Value="3"/>
      <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBox">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ScrollViewer Focusable="False" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
        </Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Pre-Order-Countdown.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Orders and settings: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Pre-order Countdown keeps everything you've pre-ordered in one list: games, films, music, books, gadgets or anything else. It counts down the days until each one comes out, remembers where you ordered it, the order number and what you still have to pay, and keeps a note every time a release date moves.
## Adding a pre-order
Add pre-order (or Ctrl+N) opens a form: what it is, the kind (4K Blu-Ray, Blu-Ray, CD, DVD, Lego, PS5 or Other) and the edition (such as Steelbook, Collector's edition or Signed; the arrow lists the ones you've used). The release date can be a day, just a month, just a year or not known yet: leave the day empty when only the month is known, and leave everything empty when it hasn't been announced. While the list is empty, Add a pre-order in the list does the same.
- On the right: the shop (the arrow lists the shops you've used), the order number, the price, whether it's paid for (Not yet, Deposit or instalments, or Paid in full), a web link to the product or the order, and notes.
- Choose picture... puts a cover (or any picture) on it; until you do, it shows a picture for its kind. Clear picture takes your picture off again.
## Instalments
Some shops (such as Amazon) let you pay in parts. Pick Deposit or instalments, type the deposit if there was one, then add each instalment: the date it comes out (type it, or press the calendar button beside the box and pick the day) and how much.
- To add several at once, type the first date, pick how many (the same day each month) and press Add; leave the amount empty to split what's left of the price evenly.
- An instalment counts as paid once its day comes, so Still to pay goes down by itself.
- The row shows the next instalment, the banner warns you before one comes out, the details list them all with a tick for the ones gone, and the calendar file includes them.

=== Your list
## The list
- On order shows everything still to come, the soonest first; anything without a day comes after the ones with one, and dates not known yet go last. The big number on each row is the days to go.
- Arrived shows what has come, the newest first, and Cancelled what you've cancelled. Everything shows the whole list.
- Kind shows one kind only, and Find shows only the pre-orders with all the words you type (title, edition, shop, order number and notes); Clear empties it.
Orange means it's out within the warning time (a week to start with), or that its day has passed and it hasn't arrived yet.
## Release dates that move
Release dates often slip. When you change the date of a pre-order, the old date is kept: the details list every change and when you made it, and the row says how many times it has moved.
## When it comes
Pick a pre-order and press On its way when the shop says it's been sent, and Arrived when it's in your hands (it notes the day).
- Cancelled moves it to the Cancelled tab, and Back on order puts it back on the list.
- Open link opens its web link, and Copy order number copies the order number, ready to paste.
## The banner
The banner at the top lists what's out today and within the warning time, anything due this month, anything whose day has passed but hasn't arrived, what's still to pay for orders out soon, and instalments coming out within the warning time.

=== More
## Export, calendar and backups
- Export... saves the whole list as a spreadsheet (CSV, opens in Excel), or a calendar file (.ics) of the release dates you know to the day, to add to Outlook, Google Calendar or a phone.
- Backup... saves everything as one zip file, and Restore a backup puts one back (what you had is saved first in the Backups folder, just in case).
## Settings
Settings has how many days before a release date to warn you, and the look (Light, Dark or the same as Windows; the look is used from the next start). Settings stays open after Save, so you can change something else; Close shuts it.
## Where your list is kept
Everything is kept on this PC in %APPDATA%\Pre-order Countdown: orders.json, settings.json, the Pictures folder and the Backups folder. About shows the full path. Nothing is sent anywhere.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region DATA
# ---------------------------------------------------------------------------
#  The list: orders.json in the data folder
# ---------------------------------------------------------------------------
$script:UK = [Globalization.CultureInfo]::GetCultureInfo('en-GB')
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:Items = New-Object 'System.Collections.Generic.List[object]'
$script:MonthNames = @('January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December')
# The kinds, A-Z with Other last (Jason's list, 2026-12-14).
$script:Kinds = [ordered]@{ '4K Blu-Ray' = [char]0xE8B2; 'Blu-Ray' = [char]0xE8B2; 'CD' = [char]0xE8D6; 'DVD' = [char]0xE8B2; 'Lego' = [char]0xE7B8; 'PS5' = [char]0xE7FC; 'Other' = [char]0xE719 }
# Kinds from before the list changed, and the same names written another way.
$script:OldKinds = @{ 'game' = 'PS5'; 'film' = 'Blu-Ray'; 'tv' = 'Blu-Ray'; 'music' = 'CD'; 'toy' = 'Lego'; 'book' = 'Other'; 'gadget' = 'Other'; '4k blu-ray' = '4K Blu-Ray'; 'blu-ray' = 'Blu-Ray'; 'cd' = 'CD'; 'dvd' = 'DVD'; 'lego' = 'Lego'; 'ps5' = 'PS5'; 'other' = 'Other' }

function Get-Today {
    <# Today (POC_TODAY sets a made-up today, for tests and screenshots). #>
    if ($env:POC_TODAY) { $d = [datetime]::MinValue; if ([datetime]::TryParseExact($env:POC_TODAY, 'yyyy-MM-dd', $script:Inv, 'None', [ref]$d)) { return $d } }
    return (Get-Date).Date
}

function ConvertTo-Money([string]$Text) {
    <# '£1,234.50', '1234.5', '12' -> 1234.5 (a [double]); '' for empty; $null if it isn't a sum of money. #>
    $t = ("$Text" -replace '[£,\s]', '').Trim()
    if (-not $t) { return '' }
    $v = 0.0
    if ([double]::TryParse($t, [Globalization.NumberStyles]::Number, $script:Inv, [ref]$v) -and $v -ge 0) { return [Math]::Round($v, 2) }
    return $null
}
function ConvertTo-PayDate([string]$Text) {
    <# '18/12/2026', '18/12/26', '18 Dec 2026', '2026-12-18' -> a date, or $null. #>
    $t = "$Text".Trim() -replace '[.\-](?=\d)', '/' -replace '\s+', ' '
    if (-not $t) { return $null }
    $d = [datetime]::MinValue
    foreach ($fmt in 'd/M/yyyy', 'd/M/yy', 'd MMM yyyy', 'd MMMM yyyy', 'yyyy/M/d') {
        if ([datetime]::TryParseExact($t, $fmt, $script:UK, 'None', [ref]$d)) { return $d.Date }
    }
    return $null
}
function Format-Money($Value) {
    if ($null -eq $Value -or "$Value" -eq '') { return '' }
    $v = [double]$Value
    if ($v -eq [Math]::Floor($v)) { return '£' + $v.ToString('N0', $script:UK) }
    return '£' + $v.ToString('N2', $script:UK)
}
function Format-MoneyBox($Value) { if ("$Value" -eq '') { return '' }; return ([double]$Value).ToString('0.00', $script:Inv) }
function Get-Number($Value) { if ($null -eq $Value -or "$Value" -eq '') { return 0.0 }; return [double]$Value }
function Get-Int($Value) { $n = 0; if ([int]::TryParse("$Value", [ref]$n)) { return $n }; return 0 }
function Get-Plural([int]$N, [string]$Word) { if ($N -eq 1) { return "1 $Word" } else { return "$N $($Word)s" } }

function New-List($Items) {
    $l = New-Object System.Collections.ArrayList
    foreach ($x in @($Items)) { if ($null -ne $x) { [void]$l.Add($x) } }
    return , $l
}
function New-Id { return [guid]::NewGuid().ToString('N') }

function ConvertTo-Item($o) {
    <# A pre-order from orders.json (or a fresh one), with every field present. #>
    $i = [pscustomobject][ordered]@{
        Id = if ($o.Id) { [string]$o.Id } else { New-Id }
        Title = [string]$o.Title
        Kind = if ($script:Kinds.Contains("$($o.Kind)")) { [string]$o.Kind } elseif ($script:OldKinds.ContainsKey("$($o.Kind)".ToLowerInvariant())) { $script:OldKinds["$($o.Kind)".ToLowerInvariant()] } else { 'Other' }
        Edition = [string]$o.Edition
        Day = Get-Int $o.Day; Month = Get-Int $o.Month; Year = Get-Int $o.Year
        Shop = [string]$o.Shop; OrderRef = [string]$o.OrderRef
        Price = if ("$($o.Price)" -ne '') { [double]$o.Price } else { '' }
        Paid = if ($o.Paid -in 'No', 'Deposit', 'Yes') { [string]$o.Paid } else { 'No' }
        Deposit = if ("$($o.Deposit)" -ne '') { [double]$o.Deposit } else { '' }
        Status = if ($o.Status -in 'Waiting', 'Dispatched', 'Arrived', 'Cancelled') { [string]$o.Status } else { 'Waiting' }
        StatusOn = [string]$o.StatusOn
        Link = [string]$o.Link; Notes = [string]$o.Notes
        Picture = if ("$($o.Picture)" -match '^[\w.-]+\.png$') { [string]$o.Picture } else { '' }
        Added = if ($o.Added) { [string]$o.Added } else { (Get-Today).ToString('yyyy-MM-dd') }
        Changes = $null
        Payments = $null
    }
    if (-not $i.Year) { $i.Month = 0; $i.Day = 0 } elseif (-not $i.Month) { $i.Day = 0 }
    $i.Changes = New-List @(foreach ($c in @($o.Changes)) { if ($c -and $c.To) { [pscustomobject][ordered]@{ On = [string]$c.On; From = [string]$c.From; To = [string]$c.To } } })
    # Instalments (such as pay-in-5 at Amazon): when each one comes out, and how much.
    $i.Payments = New-List @(@(foreach ($p in @($o.Payments)) { if ($p -and "$($p.On)" -match '^\d{4}-\d{2}-\d{2}$' -and "$($p.Amount)" -ne '') { [pscustomobject][ordered]@{ On = [string]$p.On; Amount = [double]$p.Amount } } }) | Sort-Object On)
    return $i
}

function Read-Items {
    $script:Items.Clear()
    if (-not (Test-Path -LiteralPath $script:ItemsPath)) { return }
    $raw = Get-Content -LiteralPath $script:ItemsPath -Raw -Encoding UTF8
    if (-not "$raw".Trim()) { return }
    foreach ($o in @($raw | ConvertFrom-Json)) { foreach ($x in @($o)) { if ($x.Title) { $script:Items.Add((ConvertTo-Item $x)) } } }
}

function Save-Items {
    $json = if ($script:Items.Count) { ConvertTo-Json -InputObject $script:Items.ToArray() -Depth 6 } else { '[]' }
    $tmp = "$script:ItemsPath.tmp"
    [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding $false))
    if (Test-Path -LiteralPath $script:ItemsPath) { [IO.File]::Replace($tmp, $script:ItemsPath, [NullString]::Value) } else { [IO.File]::Move($tmp, $script:ItemsPath) }
}

function Get-WarnDays { $v = "$($script:Settings.WarnDays)"; if ($v -match '^\d{1,3}$') { return [int]$v }; return 7 }
function Test-OnOrder($Item) { return ($Item.Status -eq 'Waiting' -or $Item.Status -eq 'Dispatched') }

function Get-Precision($Item) {
    <# How much of the release date is known: Day, Month, Year or None. #>
    if (-not $Item.Year) { return 'None' }
    if (-not $Item.Month) { return 'Year' }
    if (-not $Item.Day) { return 'Month' }
    return 'Day'
}
function Get-ReleaseDate($Item) {
    <# The earliest it can come out (the 1st of the month for a month, 1 January for a year), or $null. #>
    switch (Get-Precision $Item) {
        'Day' { return (New-Object datetime $Item.Year, $Item.Month, ([Math]::Min($Item.Day, [datetime]::DaysInMonth($Item.Year, $Item.Month)))) }
        'Month' { return (New-Object datetime $Item.Year, $Item.Month, 1) }
        'Year' { return (New-Object datetime $Item.Year, 1, 1) }
        default { return $null }
    }
}
function Get-SortDate($Item) {
    <# Sorting: a known day first, then a month (as its last day), then a year, then not known. #>
    switch (Get-Precision $Item) {
        'Day' { return (Get-ReleaseDate $Item) }
        'Month' { return (New-Object datetime $Item.Year, $Item.Month, ([datetime]::DaysInMonth($Item.Year, $Item.Month))).AddHours(12) }
        'Year' { return (New-Object datetime $Item.Year, 12, 31).AddHours(18) }
        default { return [datetime]::MaxValue }
    }
}
function Get-ReleaseText($Item, [switch]$Short) {
    switch (Get-Precision $Item) {
        'Day' { $d = Get-ReleaseDate $Item; if ($Short) { return $d.ToString('ddd d MMM yyyy', $script:UK) } else { return $d.ToString('dddd d MMMM yyyy', $script:UK) } }
        'Month' { return "$($script:MonthNames[$Item.Month - 1]) $($Item.Year)" }
        'Year' { return "Some time in $($Item.Year)" }
        default { return 'Not known yet' }
    }
}

function Get-DueInfo($Item) {
    <# How soon it is, for the list and the details: Text, Tone (Soft, Warn, Good, Accent), Big and Small
       (the countdown on the right of a row), Days, Due (inside the warning time) and Late (its day has passed). #>
    $t = Get-Today
    $r = @{ Text = ''; Tone = 'Soft'; Big = ''; Small = ''; Days = $null; Due = $false; Late = $false }
    if ($Item.Status -eq 'Arrived') {
        $on = [datetime]::MinValue
        $r.Text = if ([datetime]::TryParseExact($Item.StatusOn, 'yyyy-MM-dd', $script:Inv, 'None', [ref]$on)) { "Arrived $($on.ToString('ddd d MMM yyyy', $script:UK))" } else { 'Arrived' }
        $r.Tone = 'Good'; $r.Big = [string][char]0x2713; $r.Small = 'arrived'
        return $r
    }
    if ($Item.Status -eq 'Cancelled') { $r.Text = 'Cancelled'; $r.Big = [string][char]0x2013; $r.Small = 'cancelled'; return $r }
    switch (Get-Precision $Item) {
        'Day' {
            $days = [int]((Get-ReleaseDate $Item) - $t).TotalDays
            $r.Days = $days
            if ($days -gt 0) {
                $r.Big = "$days"; $r.Small = if ($days -eq 1) { 'day to go' } else { 'days to go' }
                $r.Text = if ($days -eq 1) { 'Out tomorrow' } elseif ($days -le 99) { "Out in $days days" } else { "Out in about $([Math]::Round($days / 30.4)) months" }
                if ($days -le (Get-WarnDays)) { $r.Tone = 'Warn'; $r.Due = $true }
            } elseif ($days -eq 0) {
                $r.Big = 'Today'; $r.Small = 'out today'; $r.Text = 'Out today'; $r.Tone = 'Accent'; $r.Due = $true
            } else {
                $ago = -$days
                $r.Big = "$ago"; $r.Small = if ($ago -eq 1) { 'day ago' } else { 'days ago' }
                $r.Text = "Out $(if ($ago -eq 1) { 'yesterday' } else { "$ago days ago" })"
                if ($Item.Status -eq 'Waiting') { $r.Text += ', not arrived yet'; $r.Tone = 'Warn'; $r.Late = $true }
            }
        }
        'Month' {
            $first = Get-ReleaseDate $Item
            $mon = $first.ToString('MMM', $script:UK)
            if ($first.Year -eq $t.Year -and $first.Month -eq $t.Month) { $r.Big = $mon; $r.Small = 'this month'; $r.Text = 'Due this month'; $r.Tone = 'Warn'; $r.Due = $true }
            elseif ($first -lt $t) { $r.Big = $mon; $r.Small = "$($first.Year)"; $r.Text = "Was due in $($first.ToString('MMMM yyyy', $script:UK))"; if ($Item.Status -eq 'Waiting') { $r.Tone = 'Warn'; $r.Late = $true } }
            else {
                $months = ($first.Year - $t.Year) * 12 + $first.Month - $t.Month
                $r.Big = $mon; $r.Small = "$($first.Year)"
                $r.Text = if ($months -eq 1) { 'Due next month' } else { "Due in $($first.ToString('MMMM', $script:UK)), about $months months away" }
            }
        }
        'Year' {
            $r.Big = "$($Item.Year)"; $r.Small = 'some time'
            $r.Text = if ($Item.Year -eq $t.Year) { 'Due some time this year' } elseif ($Item.Year -lt $t.Year) { "Was due in $($Item.Year)" } else { "Due some time in $($Item.Year)" }
            if ($Item.Year -lt $t.Year -and $Item.Status -eq 'Waiting') { $r.Tone = 'Warn'; $r.Late = $true }
        }
        default { $r.Big = '?'; $r.Small = 'date TBC'; $r.Text = 'Release date not known yet' }
    }
    if ($Item.Status -eq 'Dispatched') { $r.Text = "On its way  ·  $($r.Text.Substring(0, 1).ToLowerInvariant())$($r.Text.Substring(1))"; if ($r.Tone -eq 'Soft' -or $r.Tone -eq 'Warn') { $r.Tone = 'Good' } }
    return $r
}

function Get-PaymentDate($Payment) { return [datetime]::ParseExact($Payment.On, 'yyyy-MM-dd', $script:Inv) }
function Test-PaymentGone($Payment) {
    <# An instalment has come out once its day is here (today counts). #>
    return ((Get-PaymentDate $Payment) -le (Get-Today))
}
function Get-InstalmentList($Item) {
    <# The instalments, only while paying by deposit or instalments. #>
    if ($Item.Paid -ne 'Deposit' -or -not $Item.Payments) { return @() }
    return @($Item.Payments.ToArray())
}
function Get-NextPayment($Item) {
    <# The next instalment still to come out, or $null. #>
    if (-not (Test-OnOrder $Item)) { return $null }
    return @(Get-InstalmentList $Item | Where-Object { -not (Test-PaymentGone $_) })[0]
}
function Get-PaidSoFar($Item) {
    <# The deposit and the instalments that have come out. #>
    $sum = Get-Number $Item.Deposit
    foreach ($p in (Get-InstalmentList $Item)) { if (Test-PaymentGone $p) { $sum += $p.Amount } }
    return $sum
}
function Get-StillToPay($Item) {
    <# What's still to pay: nothing once paid in full, the price less the deposit and the instalments that have come out, or the whole price. #>
    if ($Item.Paid -eq 'Yes' -or -not (Test-OnOrder $Item)) { return 0.0 }
    $p = Get-Number $Item.Price
    if ($Item.Paid -eq 'Deposit') { return [Math]::Round([Math]::Max(0.0, $p - (Get-PaidSoFar $Item)), 2) }
    return $p
}
function Format-PaymentWhen($Payment) {
    <# 'today', 'tomorrow', 'on Friday 18 December' (or 'on Friday 18 December 2027' in another year). #>
    $d = Get-PaymentDate $Payment; $t = Get-Today
    if ($d -eq $t) { return 'today' }
    if ($d -eq $t.AddDays(1)) { return 'tomorrow' }
    $fmt = if ($d.Year -eq $t.Year) { 'dddd d MMMM' } else { 'dddd d MMMM yyyy' }
    return "on $($d.ToString($fmt, $script:UK))"
}
function Get-PaidText($Item) {
    switch ($Item.Paid) {
        'Yes' { return 'Paid in full' }
        'Deposit' {
            $list = @(Get-InstalmentList $Item)
            if (-not $list.Count) { if ("$($Item.Deposit)" -ne '') { return "Deposit paid ($(Format-Money $Item.Deposit))" } else { return 'Deposit paid' } }
            $gone = @($list | Where-Object { Test-PaymentGone $_ }).Count
            $parts = @()
            if ("$($Item.Deposit)" -ne '') { $parts += "deposit $(Format-Money $Item.Deposit)" }
            $parts += "$gone of $($list.Count) instalments"
            return "$(Format-Money (Get-PaidSoFar $Item)) so far ($($parts -join ', '))"
        }
        default { return 'Not paid yet' }
    }
}

# Pictures: each pre-order's cover is a small PNG (at most 300 pixels on its longer side) in the Pictures folder.
$script:PicturesDir = Join-Path $script:DataDir 'Pictures'
$script:PictureCache = @{}
function Get-PicturePath([string]$Name) { if ($Name) { return (Join-Path $script:PicturesDir $Name) } else { return $null } }
function Get-PictureImage([string]$Name) {
    <# The cover as a frozen image, or $null (the kind's picture shows instead). #>
    $path = Get-PicturePath $Name
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $null }
    if ($script:PictureCache.ContainsKey($Name)) { return $script:PictureCache[$Name] }
    try {
        $ms = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
        $bi = New-Object Windows.Media.Imaging.BitmapImage
        $bi.BeginInit(); $bi.CacheOption = 'OnLoad'; $bi.StreamSource = $ms; $bi.EndInit(); $bi.Freeze()
        $script:PictureCache[$Name] = $bi
        return $bi
    } catch { Write-AppLog "Picture $Name can't be read: $($_.Exception.Message)"; return $null }
}
function Get-PictureBrush([string]$Name) {
    $img = Get-PictureImage $Name
    if (-not $img) { return $null }
    $b = [Windows.Media.ImageBrush]::new($img)   # ::new, not New-Object: a list binding can't use a wrapped brush
    $b.Stretch = 'UniformToFill'; $b.Freeze()
    return $b
}
function New-PictureFile([string]$Source) {
    <# Turns any picture (JPG, PNG, BMP, GIF, TIFF) into a PNG of at most 300 pixels on its longer side, the right way up. Returns the new file's name. #>
    $ms = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($Source))
    $frame = [Windows.Media.Imaging.BitmapFrame]::Create($ms, [Windows.Media.Imaging.BitmapCreateOptions]::None, [Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
    [Windows.Media.Imaging.BitmapSource]$img = $frame
    $turn = 0
    try { switch ([int]$frame.Metadata.GetQuery('/app1/ifd/{ushort=274}')) { 3 { $turn = 180 } 6 { $turn = 90 } 8 { $turn = 270 } } } catch { $turn = 0 }   # no camera turn noted (PNG, BMP and so on)
    if ($turn) { $img = New-Object Windows.Media.Imaging.TransformedBitmap $img, (New-Object Windows.Media.RotateTransform $turn) }
    $side = [Math]::Max($img.PixelWidth, $img.PixelHeight)
    if ($side -lt 1) { throw 'The picture is empty.' }
    if ($side -gt 300) { $k = 300.0 / $side; $img = New-Object Windows.Media.Imaging.TransformedBitmap $img, (New-Object Windows.Media.ScaleTransform $k, $k) }
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($img))
    if (-not (Test-Path -LiteralPath $script:PicturesDir)) { New-Item -ItemType Directory -Path $script:PicturesDir -Force | Out-Null }
    $name = "$(New-Id).png"
    $fs = [IO.File]::Create((Get-PicturePath $name))
    try { $enc.Save($fs) } finally { $fs.Dispose() }
    return $name
}
function Remove-PictureFile([string]$Name) {
    $path = Get-PicturePath $Name
    if ($path -and (Test-Path -LiteralPath $path)) { try { Remove-Item -LiteralPath $path -Force } catch { Write-AppLog "Couldn't remove picture $($Name): $($_.Exception.Message)" } }
    if ($Name) { $script:PictureCache.Remove($Name) }
}
function Get-PictureToOpen($Owner) {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Choose a cover or picture'; $dlg.Filter = 'Pictures|*.jpg;*.jpeg;*.png;*.bmp;*.gif;*.tif;*.tiff;*.webp|All files|*.*'
    if ($dlg.ShowDialog($Owner)) { return $dlg.FileName } else { return $null }
}

function Get-UsedValue([string]$Field, [string[]]$Start) {
    $a = @($Start) + @($script:Items | ForEach-Object { $_.$Field } | Where-Object { $_ -and "$_".Trim() } | ForEach-Object { "$_".Trim() })
    return @($a | Where-Object { $_ } | Sort-Object -Unique)
}

function Test-Link([string]$Text) { return ("$Text".Trim() -match '^(https?://|www\.)\S+$') }
function Open-Link([string]$Text) {
    $u = "$Text".Trim(); if ($u -notmatch '^[a-z]+://') { $u = "https://$u" }
    try { Start-Process $u } catch { Set-Status "Couldn't open $u" 'Bad' }
}

function New-MenuResource([Windows.FrameworkElement]$Anchor) {
    <# A pop-up isn't inside the window, so it gets the window's styles this way. #>
    $rd = New-Object Windows.ResourceDictionary
    $win = [Windows.Window]::GetWindow($Anchor)
    if ($win) { $rd.MergedDictionaries.Add($win.Resources) }
    return $rd
}

function Show-ValueMenu {
    <# A drop-down of earlier values under a small arrow button; picking one fills the box. #>
    param([Windows.Controls.Button]$Button, [Windows.Controls.TextBox]$Box, [string[]]$Values, [string]$Empty)
    $menu = New-Object Windows.Controls.ContextMenu
    $menu.Resources = New-MenuResource $Button
    if (-not $Values.Count) { $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $Empty; $mi.IsEnabled = $false; [void]$menu.Items.Add($mi) }
    foreach ($v in $Values) {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $v; $mi.Tag = $Box
        $mi.Add_Click({ $this.Tag.Text = [string]$this.Header; $this.Tag.Focus() | Out-Null; $this.Tag.CaretIndex = $this.Tag.Text.Length })
        [void]$menu.Items.Add($mi)
    }
    $menu.PlacementTarget = $Box; $menu.Placement = 'Bottom'; $menu.MinWidth = $Box.ActualWidth
    $menu.IsOpen = $true
}

# A small month calendar that drops down under a date box, in the app's own look.
$script:DatePickXaml = @'
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="8" Padding="10" TextElement.FontFamily="Segoe UI" TextElement.FontSize="13" TextElement.Foreground="{Ink}">
  <Border.Resources>
STYLES
    <Style x:Key="Day" TargetType="Button">
      <Setter Property="Width" Value="36"/><Setter Property="Height" Value="32"/><Setter Property="Margin" Value="1"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="Transparent"/><Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
  </Border.Resources>
  <StackPanel>
    <DockPanel Margin="0,0,0,6">
      <Button x:Name="DpPrev" DockPanel.Dock="Left" Style="{StaticResource Icon}" Content="&#xE76B;" Margin="0" ToolTip="Month before"/>
      <Button x:Name="DpNext" DockPanel.Dock="Right" Style="{StaticResource Icon}" Content="&#xE76C;" Margin="0" ToolTip="Next month"/>
      <TextBlock x:Name="DpTitle" FontWeight="SemiBold" FontSize="14" HorizontalAlignment="Center" VerticalAlignment="Center"/>
    </DockPanel>
    <UniformGrid x:Name="DpNames" Columns="7" Rows="1"/>
    <UniformGrid x:Name="DpDays" Columns="7"/>
    <Button x:Name="DpToday" Content="Today" Style="{StaticResource Small}" HorizontalAlignment="Left" Margin="0,6,0,0"/>
  </StackPanel>
</Border>
'@

function Show-DatePick {
    <# Opens the calendar under $Box; picking a day writes it into the box as 18/12/2026. The popup outlives this call, so its state lives in $script:DatePick. #>
    param([Windows.Controls.Button]$Button, [Windows.Controls.TextBox]$Box)
    $root = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $script:DatePickXaml))))
    $pop = New-Object Windows.Controls.Primitives.Popup
    $pop.Child = $root; $pop.StaysOpen = $false; $pop.AllowsTransparency = $true
    $pop.PlacementTarget = $Box; $pop.Placement = 'Bottom'; $pop.VerticalOffset = 4
    $cur = ConvertTo-PayDate $Box.Text
    $m = if ($cur) { $cur } else { Get-Today }
    $script:DatePick = @{ Pop = $pop; Root = $root; Box = $Box; Picked = $cur; Month = (New-Object DateTime $m.Year, $m.Month, 1) }
    Update-DatePick
    $root.FindName('DpPrev').Add_Click({ $script:DatePick.Month = $script:DatePick.Month.AddMonths(-1); Update-DatePick })
    $root.FindName('DpNext').Add_Click({ $script:DatePick.Month = $script:DatePick.Month.AddMonths(1); Update-DatePick })
    $root.FindName('DpToday').Add_Click({ Set-DatePick (Get-Today) })
    $pop.IsOpen = $true
}
function Set-DatePick([datetime]$Day) {
    $dp = $script:DatePick
    $dp.Box.Text = $Day.ToString('dd/MM/yyyy', $script:Inv); $dp.Pop.IsOpen = $false
    $dp.Box.Focus() | Out-Null; $dp.Box.CaretIndex = $dp.Box.Text.Length
}
function Update-DatePick {
    <# Draws the month: day names, then six weeks starting on a Monday. #>
    $dp = $script:DatePick
    $grid = $dp.Root.FindName('DpDays')
    $grid.Children.Clear()
    $dp.Root.FindName('DpTitle').Text = $dp.Month.ToString('MMMM yyyy', $script:UK)
    $names = $dp.Root.FindName('DpNames')
    if (-not $names.Children.Count) {
        foreach ($n in 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su') {
            $t = New-Object Windows.Controls.TextBlock; $t.Text = $n; $t.FontSize = 12; $t.Foreground = Get-Brush 'Soft'
            $t.HorizontalAlignment = 'Center'; $t.Margin = '0,0,0,4'; [void]$names.Children.Add($t)
        }
    }
    $first = $dp.Month.AddDays(-((([int]$dp.Month.DayOfWeek) + 6) % 7))
    for ($n = 0; $n -lt 42; $n++) {
        $d = $first.AddDays($n)
        $b = New-Object Windows.Controls.Button; $b.Style = $dp.Root.FindResource('Day'); $b.Content = "$($d.Day)"; $b.Tag = $d
        $b.ToolTip = $d.ToString('dddd d MMMM yyyy', $script:UK)
        if ($d.Month -ne $dp.Month.Month) { $b.Foreground = Get-Brush 'Soft'; $b.Opacity = 0.6 }
        if ($d -eq (Get-Today)) { $b.BorderBrush = Get-Brush 'Accent' }
        if ($dp.Picked -and $d -eq $dp.Picked) { $b.Background = $script:BrushConv.ConvertFromString($script:AccentColour); $b.Foreground = Get-Brush 'AccentInk'; $b.Opacity = 1 }
        $b.Add_Click({ Set-DatePick $this.Tag })
        [void]$grid.Children.Add($b)
    }
}
#endregion DATA

#region FORMS
# ---------------------------------------------------------------------------
#  Add or change a pre-order; Settings
# ---------------------------------------------------------------------------
$script:ItemXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="880" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,14,22,16">
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="20"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <StackPanel>
        <DockPanel Margin="0,2,0,0">
          <Border DockPanel.Dock="Left" Width="64" Height="64" CornerRadius="8" Background="{Band}" Margin="0,0,14,0" ClipToBounds="True">
            <Grid>
              <TextBlock x:Name="EdGlyph" FontFamily="Segoe MDL2 Assets" FontSize="26" Foreground="{Accent}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              <Image x:Name="EdPicture" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"/>
            </Grid>
          </Border>
          <WrapPanel VerticalAlignment="Center">
            <Button x:Name="BtnPicture" Content="Choose picture..." Style="{StaticResource Small}" Margin="0,0,6,4" ToolTip="A cover or any picture"/>
            <Button x:Name="BtnNoPicture" Content="Clear picture" Style="{StaticResource Small}" Margin="0,0,0,4" ToolTip="Take the picture off"/>
          </WrapPanel>
        </DockPanel>
        <TextBlock Text="What it is" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdTitle" Style="{StaticResource ClearBox}" ToolTip="Such as the game, film, album or book's title"/>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="125"/><ColumnDefinition Width="10"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <StackPanel>
            <TextBlock Text="Kind" Style="{StaticResource Label}"/>
            <ComboBox x:Name="EdKind" Margin="0"/>
          </StackPanel>
          <StackPanel Grid.Column="2">
            <TextBlock Text="Edition" Style="{StaticResource Label}"/>
            <DockPanel>
              <Button x:Name="BtnEdition" DockPanel.Dock="Right" Style="{StaticResource Icon}" Content="&#xE70D;" Margin="6,0,0,0" ToolTip="Editions and formats you've used"/>
              <TextBox x:Name="EdEdition" Style="{StaticResource ClearBox}" ToolTip="Such as Steelbook, Collector's edition or Signed (or leave it empty)"/>
            </DockPanel>
          </StackPanel>
        </Grid>
        <TextBlock Text="Release date" Style="{StaticResource Label}"/>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="84"/><ColumnDefinition Width="8"/><ColumnDefinition Width="*"/><ColumnDefinition Width="8"/><ColumnDefinition Width="90"/></Grid.ColumnDefinitions>
          <ComboBox x:Name="EdDay" Margin="0" ToolTip="Leave it on Day when only the month is known"/>
          <ComboBox x:Name="EdMonth" Grid.Column="2" Margin="0" ToolTip="Leave it on Month when only the year is known"/>
          <TextBox x:Name="EdYear" Grid.Column="4" Height="32" ToolTip="Such as 2027 (empty when the date isn't known yet)"/>
        </Grid>
        <TextBlock x:Name="EdDateNote" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,6,0,0"/>
      </StackPanel>
      <StackPanel Grid.Column="2">
        <TextBlock Text="Shop" Style="{StaticResource Label}" Margin="0,2,0,4"/>
        <DockPanel>
          <Button x:Name="BtnShop" DockPanel.Dock="Right" Style="{StaticResource Icon}" Content="&#xE70D;" Margin="6,0,0,0" ToolTip="Shops you've used"/>
          <TextBox x:Name="EdShop" Style="{StaticResource ClearBox}" ToolTip="Where you ordered it (or leave it empty)"/>
        </DockPanel>
        <TextBlock Text="Order number" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdOrderRef" Style="{StaticResource ClearBox}"/>
        <TextBlock Text="Price" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdPrice" Style="{StaticResource ClearBox}" ToolTip="Such as 69.99 (or leave it empty)"/>
        <TextBlock Text="Paid" Style="{StaticResource Label}"/>
        <StackPanel Orientation="Horizontal">
          <RadioButton x:Name="EdPaidNo" Content="Not yet" GroupName="Paid" Margin="0,2,18,0"/>
          <RadioButton x:Name="EdPaidDeposit" Content="Deposit or instalments" GroupName="Paid" Margin="0,2,18,0"/>
          <RadioButton x:Name="EdPaidYes" Content="Paid in full" GroupName="Paid" Margin="0,2,0,0"/>
        </StackPanel>
        <StackPanel x:Name="EdDepositRow" Margin="0,8,0,0">
          <DockPanel>
            <TextBlock Text="Deposit paid" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,10,0"/>
            <TextBox x:Name="EdDeposit" Style="{StaticResource ClearBox}" ToolTip="Such as 10 (or leave it empty when there wasn't one)"/>
          </DockPanel>
          <DockPanel Margin="0,10,0,4">
            <Button x:Name="BtnPayRemove" DockPanel.Dock="Right" Content="Remove" Style="{StaticResource Small}" Margin="0" ToolTip="Take the picked instalment off"/>
            <TextBlock Text="Instalments: when each one comes out" Foreground="{Soft}" VerticalAlignment="Center"/>
          </DockPanel>
          <ListBox x:Name="EdPayments" Style="{StaticResource MiniList}" Height="96" DisplayMemberPath="Text"/>
          <TextBlock x:Name="EdPayNote" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,4,0,0"/>
          <Grid Margin="0,6,0,0">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="6"/><ColumnDefinition Width="90"/><ColumnDefinition Width="6"/><ColumnDefinition Width="108"/><ColumnDefinition Width="6"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <TextBlock Text="Date" Foreground="{Soft}" FontSize="12" Margin="0,0,0,3"/>
            <TextBlock Grid.Column="2" Text="Amount" Foreground="{Soft}" FontSize="12" Margin="0,0,0,3"/>
            <TextBlock Grid.Column="4" Text="How many" Foreground="{Soft}" FontSize="12" Margin="0,0,0,3"/>
            <DockPanel Grid.Row="1">
              <Button x:Name="BtnPayCal" DockPanel.Dock="Right" Style="{StaticResource Icon}" Content="&#xE787;" Margin="4,0,0,0" ToolTip="Pick the date from a calendar"/>
              <TextBox x:Name="EdPayDate" Style="{StaticResource ClearBox}" ToolTip="When it comes out, such as 18/12/2026"/>
            </DockPanel>
            <TextBox x:Name="EdPayAmount" Grid.Row="1" Grid.Column="2" Style="{StaticResource ClearBox}" ToolTip="How much, such as 25 (leave it empty to split what's left evenly)"/>
            <ComboBox x:Name="EdPayTimes" Grid.Row="1" Grid.Column="4" Margin="0" ToolTip="More than one: the same day each month"/>
            <Button x:Name="BtnPayAdd" Grid.Row="1" Grid.Column="6" Content="Add" Style="{StaticResource Small}" Margin="0" ToolTip="Add the instalment(s) to the list"/>
          </Grid>
        </StackPanel>
        <TextBlock Text="Web link (the product or your order)" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdLink" Style="{StaticResource ClearBox}"/>
        <TextBlock Text="Notes" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdNotes" Style="{StaticResource ClearBox}" Height="70" AcceptsReturn="True" TextWrapping="Wrap" VerticalContentAlignment="Top" Padding="8,6,30,6" VerticalScrollBarVisibility="Auto"/>
      </StackPanel>
    </Grid>
    <DockPanel Margin="0,18,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="EdMessage" Foreground="{Bad}" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-EditItem {
    <# The form for a new pre-order ($Item = $null) or an existing one. Returns the pre-order saved, or $null. #>
    param($Item)
    $w = New-XamlWindow $script:ItemXaml $script:Window
    $w.Title = if ($Item) { "Change: $($Item.Title)" } else { 'Add a pre-order' }
    $f = @{}
    foreach ($n in 'EdGlyph', 'EdPicture', 'BtnPicture', 'BtnNoPicture', 'EdTitle', 'EdKind', 'BtnEdition', 'EdEdition', 'EdDay', 'EdMonth', 'EdYear', 'EdDateNote',
                   'BtnShop', 'EdShop', 'EdOrderRef', 'EdPrice', 'EdPaidNo', 'EdPaidDeposit', 'EdPaidYes', 'EdDepositRow', 'EdDeposit', 'BtnPayRemove', 'EdPayments', 'EdPayNote', 'EdPayDate', 'BtnPayCal', 'EdPayAmount', 'EdPayTimes', 'BtnPayAdd', 'EdLink', 'EdNotes', 'EdMessage', 'BtnSave', 'BtnCancel') { $f[$n] = $w.FindName($n) }
    $src = if ($Item) { $Item } else { ConvertTo-Item ([pscustomobject]@{ Title = ''; Kind = $(if ($script:LastKind) { $script:LastKind } else { '4K Blu-Ray' }) }) }
    foreach ($k in $script:Kinds.Keys) { [void]$f.EdKind.Items.Add($k) }
    $f.EdKind.SelectedItem = $src.Kind
    [void]$f.EdDay.Items.Add('Day'); for ($n = 1; $n -le 31; $n++) { [void]$f.EdDay.Items.Add("$n") }
    [void]$f.EdMonth.Items.Add('Month'); foreach ($m in $script:MonthNames) { [void]$f.EdMonth.Items.Add($m) }
    $f.EdDay.SelectedIndex = $src.Day; $f.EdMonth.SelectedIndex = $src.Month
    $f.EdYear.Text = if ($src.Year) { "$($src.Year)" } else { '' }
    $f.EdTitle.Text = $src.Title; $f.EdEdition.Text = $src.Edition; $f.EdShop.Text = $src.Shop; $f.EdOrderRef.Text = $src.OrderRef
    $f.EdPrice.Text = Format-MoneyBox $src.Price; $f.EdDeposit.Text = Format-MoneyBox $src.Deposit
    switch ($src.Paid) { 'Yes' { $f.EdPaidYes.IsChecked = $true } 'Deposit' { $f.EdPaidDeposit.IsChecked = $true } default { $f.EdPaidNo.IsChecked = $true } }
    $f.EdLink.Text = $src.Link; $f.EdNotes.Text = $src.Notes
    $showPaid = { $f.EdDepositRow.Visibility = if ($f.EdPaidDeposit.IsChecked) { 'Visible' } else { 'Collapsed' } }
    & $showPaid
    foreach ($b in $f.EdPaidNo, $f.EdPaidDeposit, $f.EdPaidYes) { $b.Add_Checked($showPaid) }
    $state = @{ Saved = $null; Picture = $src.Picture; New = @() }
    # Instalments: a working copy, saved with the rest.
    $pays = New-Object System.Collections.ArrayList
    foreach ($p in @($src.Payments)) { if ($p) { [void]$pays.Add([pscustomobject]@{ On = $p.On; Amount = $p.Amount }) } }
    [void]$f.EdPayTimes.Items.Add('Once'); for ($n = 2; $n -le 12; $n++) { [void]$f.EdPayTimes.Items.Add("$n, monthly") }
    $f.EdPayTimes.SelectedIndex = 0
    $showPays = {
        $sorted = @($pays.ToArray() | Sort-Object On)
        $pays.Clear(); foreach ($p in $sorted) { [void]$pays.Add($p) }
        $f.EdPayments.ItemsSource = @(foreach ($p in $sorted) {
                $gone = if (Test-PaymentGone $p) { '  (paid)' } else { '' }
                [pscustomobject]@{ P = $p; Text = "$((Get-PaymentDate $p).ToString('ddd d MMM yyyy', $script:UK))    $(Format-Money $p.Amount)$gone" } })
        $sum = 0.0; foreach ($p in $sorted) { $sum += $p.Amount }
        $dep = ConvertTo-Money $f.EdDeposit.Text; $pr = ConvertTo-Money $f.EdPrice.Text
        $f.EdPayNote.Text = if (-not $sorted.Count) { 'None yet. Add each one, or the first with how many and the same day each month.' }
            else {
                $all = $sum + $(if ($dep) { [double]$dep } else { 0 })
                $t = "$(Get-Plural $sorted.Count 'instalment') of $(Format-Money $sum)"
                if ($dep) { $t += ", $(Format-Money $all) with the deposit" }
                if ($pr -and [Math]::Abs($all - [double]$pr) -ge 0.01) { $t += ". The price is $(Format-Money $pr)" }
                "$t."
            }
        $f.BtnPayRemove.IsEnabled = [bool]$sorted.Count
    }
    & $showPays
    $f.EdDeposit.Add_TextChanged($showPays); $f.EdPrice.Add_TextChanged($showPays)
    $f.BtnPayRemove.Add_Click({
            $r = $f.EdPayments.SelectedItem
            if (-not $r) { $f.EdMessage.Text = 'Pick the instalment to take off.'; return }
            $pays.Remove($r.P); $f.EdMessage.Text = ''; & $showPays
        })
    $f.BtnPayCal.Add_Click({ Show-DatePick $f.BtnPayCal $f.EdPayDate })
    $f.BtnPayAdd.Add_Click({
            $d = ConvertTo-PayDate $f.EdPayDate.Text
            if (-not $d) { $f.EdMessage.Text = 'The instalment''s date: type it like 18/12/2026.'; $f.EdPayDate.Focus() | Out-Null; return }
            $times = $f.EdPayTimes.SelectedIndex + 1
            $amt = ConvertTo-Money $f.EdPayAmount.Text
            if ($null -eq $amt -or "$amt" -eq '0') { $f.EdMessage.Text = 'The amount can''t be read: type it like 25.'; $f.EdPayAmount.Focus() | Out-Null; return }
            $each = @()
            if ("$amt" -ne '') { for ($n = 0; $n -lt $times; $n++) { $each += [double]$amt } }
            else {
                # No amount: split what's left of the price evenly, the last one taking the odd pennies.
                $pr = ConvertTo-Money $f.EdPrice.Text; $dep = ConvertTo-Money $f.EdDeposit.Text
                if (-not $pr) { $f.EdMessage.Text = 'Type the amount, or the price first so what''s left can be split.'; $f.EdPayAmount.Focus() | Out-Null; return }
                $left = [double]$pr - $(if ($dep) { [double]$dep } else { 0 }); foreach ($p in $pays) { $left -= $p.Amount }
                $left = [Math]::Round($left, 2)
                if ($left -le 0) { $f.EdMessage.Text = 'Nothing is left to pay: the deposit and instalments already make the price.'; return }
                $part = [Math]::Floor($left / $times * 100) / 100
                for ($n = 0; $n -lt $times; $n++) { $each += $(if ($n -eq $times - 1) { [Math]::Round($left - $part * ($times - 1), 2) } else { $part }) }
            }
            for ($n = 0; $n -lt $times; $n++) {
                $day = $d.AddMonths($n)
                [void]$pays.Add([pscustomobject]@{ On = $day.ToString('yyyy-MM-dd'); Amount = $each[$n] })
            }
            $f.EdPayDate.Text = ''; $f.EdPayAmount.Text = ''; $f.EdPayTimes.SelectedIndex = 0; $f.EdMessage.Text = ''
            & $showPays
        })
    $showPic = {
        $f.EdGlyph.Text = [string]$script:Kinds[[string]$f.EdKind.SelectedItem]
        $f.EdPicture.Source = Get-PictureImage $state.Picture
        $f.BtnNoPicture.Visibility = if ($state.Picture) { 'Visible' } else { 'Collapsed' }
    }
    & $showPic
    $f.EdKind.Add_SelectionChanged($showPic)
    $dateNote = {
        $y = Get-Int $f.EdYear.Text.Trim()
        $f.EdDateNote.Text = if (-not $f.EdYear.Text.Trim()) { 'No year: the date is not known yet.' }
            elseif ($f.EdMonth.SelectedIndex -eq 0) { "Only the year: some time in $y." }
            elseif ($f.EdDay.SelectedIndex -eq 0) { "Only the month: $($script:MonthNames[$f.EdMonth.SelectedIndex - 1]) $y." }
            else { '' }
        $f.EdDateNote.Visibility = if ($f.EdDateNote.Text) { 'Visible' } else { 'Collapsed' }
    }
    & $dateNote
    $f.EdDay.Add_SelectionChanged($dateNote); $f.EdMonth.Add_SelectionChanged($dateNote); $f.EdYear.Add_TextChanged($dateNote)
    $f.BtnEdition.Add_Click({ Show-ValueMenu $f.BtnEdition $f.EdEdition (Get-UsedValue 'Edition' @()) 'None used yet' })
    $f.BtnShop.Add_Click({ Show-ValueMenu $f.BtnShop $f.EdShop (Get-UsedValue 'Shop' @()) 'No shops used yet' })
    $f.BtnCancel.Add_Click({ $w.Close() })
    $f.BtnPicture.Add_Click({
            $file = Get-PictureToOpen $w
            if (-not $file) { return }
            try { $n = New-PictureFile $file }
            catch { $f.EdMessage.Text = "That picture can't be opened: $($_.Exception.Message)"; return }
            $state.New += $n; $state.Picture = $n; $f.EdMessage.Text = ''
            & $showPic
        })
    $f.BtnNoPicture.Add_Click({ $state.Picture = ''; & $showPic })
    $w.Add_Closed({
            # Pictures chosen but not kept are tidied away.
            foreach ($n in $state.New) { if (-not $state.Saved -or $n -ne $state.Saved.Picture) { Remove-PictureFile $n } }
        })
    $f.BtnSave.Add_Click({
            $title = $f.EdTitle.Text.Trim()
            if (-not $title) { $f.EdMessage.Text = 'What is it? Type its title.'; $f.EdTitle.Focus() | Out-Null; return }
            $day = $f.EdDay.SelectedIndex; $month = $f.EdMonth.SelectedIndex; $yt = $f.EdYear.Text.Trim()
            $year = 0
            if ($yt) {
                if ($yt -notmatch '^\d{4}$' -or [int]$yt -lt 1970 -or [int]$yt -gt 2200) { $f.EdMessage.Text = 'The year: four figures, such as 2027 (or leave it empty when the date is not known).'; $f.EdYear.Focus() | Out-Null; return }
                $year = [int]$yt
            } elseif ($day -or $month) { $f.EdMessage.Text = 'Type the year too, or set the day and month back to Day and Month.'; $f.EdYear.Focus() | Out-Null; return }
            if ($day -and -not $month) { $f.EdMessage.Text = 'Pick the month too, or set the day back to Day.'; $f.EdMonth.Focus() | Out-Null; return }
            if ($day -and $day -gt [datetime]::DaysInMonth($year, $month)) { $f.EdMessage.Text = "$($script:MonthNames[$month - 1]) $year has only $([datetime]::DaysInMonth($year, $month)) days."; $f.EdDay.Focus() | Out-Null; return }
            $price = ConvertTo-Money $f.EdPrice.Text
            if ($null -eq $price) { $f.EdMessage.Text = 'The price can''t be read: type it like 69.99, or leave it empty.'; $f.EdPrice.Focus() | Out-Null; return }
            $paid = if ($f.EdPaidYes.IsChecked) { 'Yes' } elseif ($f.EdPaidDeposit.IsChecked) { 'Deposit' } else { 'No' }
            $deposit = if ($paid -eq 'Deposit') { ConvertTo-Money $f.EdDeposit.Text } else { '' }
            if ($null -eq $deposit) { $f.EdMessage.Text = 'The deposit can''t be read: type it like 10, or leave it empty.'; $f.EdDeposit.Focus() | Out-Null; return }
            if ($paid -eq 'Deposit' -and "$deposit" -ne '' -and "$price" -ne '' -and [double]$deposit -gt [double]$price) { $f.EdMessage.Text = 'The deposit is more than the price.'; $f.EdDeposit.Focus() | Out-Null; return }
            if ($paid -eq 'Deposit' -and ($f.EdPayDate.Text.Trim() -or $f.EdPayAmount.Text.Trim())) { $f.EdMessage.Text = 'Press Add to put that instalment on the list (or clear its boxes).'; $f.BtnPayAdd.Focus() | Out-Null; return }
            $twin = @($script:Items | Where-Object { $_ -ne $Item -and $_.Title -eq $title -and $_.Edition -eq $f.EdEdition.Text.Trim() -and (Test-OnOrder $_) })
            if ($twin.Count -and -not (Show-AppMessage "$title is already on order. Add it again?" 'Add a pre-order' 'Add again' 'Go back' $w)) { return }
            $t = if ($Item) { $Item } else { $src }
            # A moved release date is noted, so the details can show how often it has slipped.
            if ($Item) {
                $before = Get-ReleaseText $t -Short
                $probe = [pscustomobject]@{ Day = $day; Month = $month; Year = $year }
                $after = Get-ReleaseText $probe -Short
                if ($before -ne $after) { [void]$t.Changes.Add([pscustomobject][ordered]@{ On = (Get-Today).ToString('yyyy-MM-dd'); From = $before; To = $after }) }
            }
            if ($t.Picture -and $t.Picture -ne $state.Picture) { Remove-PictureFile $t.Picture }
            $t.Picture = $state.Picture
            $t.Title = $title; $t.Kind = [string]$f.EdKind.SelectedItem; $t.Edition = $f.EdEdition.Text.Trim()
            $t.Day = $day; $t.Month = $month; $t.Year = $year
            $t.Shop = $f.EdShop.Text.Trim(); $t.OrderRef = $f.EdOrderRef.Text.Trim(); $t.Price = $price; $t.Paid = $paid; $t.Deposit = $deposit
            $t.Payments = New-List @(if ($paid -eq 'Deposit') { foreach ($p in $pays) { [pscustomobject][ordered]@{ On = $p.On; Amount = [double]$p.Amount } } })
            $t.Link = $f.EdLink.Text.Trim(); $t.Notes = $f.EdNotes.Text.Trim()
            $script:LastKind = $t.Kind
            $state.Saved = $t
            $w.Close()
        })
    $w.Add_ContentRendered({ $f.EdTitle.Focus() | Out-Null })
    [void]$w.ShowDialog()
    return $state.Saved
}

$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="540" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="Warnings" Style="{StaticResource Section}"/>
    <DockPanel Margin="0,4,0,0">
      <TextBox x:Name="StWarn" DockPanel.Dock="Right" Width="70" Height="32"/>
      <TextBlock Text="Days before a release date" VerticalAlignment="Center"/>
    </DockPanel>
    <TextBlock Text="Look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts." Foreground="{Soft}" FontSize="12" Margin="0,10,0,0"/>
    <DockPanel Margin="0,18,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnClose" Content="Close" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    <# Settings: stays open after Save (house rule); Close shuts it. #>
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'StWarn', 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnClose') { $f[$n] = $w.FindName($n) }
    $f.StWarn.Text = "$(Get-WarnDays)"
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'System' { $f.StSystem.IsChecked = $true } default { $f.StLight.IsChecked = $true } }
    $clear = { $f.StMessage.Text = '' }
    $f.StWarn.Add_TextChanged($clear)
    foreach ($b in $f.StLight, $f.StDark, $f.StSystem) { $b.Add_Click($clear) }
    $f.BtnClose.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            if ($f.StWarn.Text.Trim() -notmatch '^\d{1,3}$') { $f.StMessage.Foreground = Get-Brush 'Bad'; $f.StMessage.Text = 'Warnings: a number of days, such as 7.'; $f.StWarn.Focus() | Out-Null; return }
            $script:Settings.WarnDays = $f.StWarn.Text.Trim()
            $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StSystem.IsChecked) { 'System' } else { 'Light' }
            Save-AppSetting
            Show-Items
            $f.StMessage.Foreground = Get-Brush 'Good'
            $f.StMessage.Text = if ($script:Settings.Look -ne $script:StartLook) { 'Saved. The new look is used the next time the app starts.' } else { 'Saved.' }
        })
    [void]$w.ShowDialog()
}
#endregion FORMS

#region EXPORT
# ---------------------------------------------------------------------------
#  A spreadsheet, a calendar file and backups
# ---------------------------------------------------------------------------
function Get-ExcelText([string]$Value) {
    <# Excel turns 1-2 into a date and 007 into 7: values like those are written as ="..." so they stay as typed. #>
    $v = "$Value"
    if ($v -match '^\s*[-+]?[\d\s./:,-]+\s*$' -and $v -notmatch '^[1-9]\d{0,14}$' -and $v -notmatch '^\d+\.\d{2}$') { return '="' + $v.Replace('"', '""') + '"' }
    if ($v -match '^[=+\-@]') { return '="' + $v.Replace('"', '""') + '"' }
    return $v
}

function Write-Csv([string]$Path, [string[]]$Head, [object[]]$Rows, [string[]]$AsIs) {
    <# Rows are ordered hashtables in the order of $Head; keys in $AsIs are numbers Excel should read as numbers. #>
    $q = { param($s) '"' + "$s".Replace('"', '""') + '"' }
    $sb = New-Object Text.StringBuilder
    [void]$sb.AppendLine((($Head | ForEach-Object { & $q $_ }) -join ','))
    foreach ($r in $Rows) {
        $cells = foreach ($k in $r.Keys) { if ($AsIs -contains $k) { & $q $r[$k] } else { & $q (Get-ExcelText (("$($r[$k])") -replace "`r?`n", ' ')) } }
        [void]$sb.AppendLine(($cells -join ','))
    }
    [IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object Text.UTF8Encoding $true))
}

function Get-SavePath([string]$Title, [string]$Filter, [string]$Name, [string]$Path) {
    if ($Path) { return $Path }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = $Title; $dlg.Filter = $Filter; $dlg.FileName = $Name
    if ($dlg.ShowDialog($script:Window)) { return $dlg.FileName }
    return $null
}

$script:StatusWords = @{ Waiting = 'On order'; Dispatched = 'On its way'; Arrived = 'Arrived'; Cancelled = 'Cancelled' }

function Export-ItemsCsv {
    param([string]$Path)   # given: skip the save box
    $file = Get-SavePath 'Save the list as a spreadsheet' 'CSV spreadsheet (opens in Excel)|*.csv' "Pre-orders $((Get-Today).ToString('yyyy-MM-dd')).csv" $Path
    if (-not $file) { return }
    $rows = foreach ($i in ($script:Items.ToArray() | Sort-Object { Get-SortDate $_ }, Title)) {
        $d = Get-DueInfo $i
        [ordered]@{ Title = $i.Title; Kind = $i.Kind; Edition = $i.Edition
            Release = $(if ((Get-Precision $i) -eq 'Day') { (Get-ReleaseDate $i).ToString('dd/MM/yyyy') } else { Get-ReleaseText $i })
            Days = $(if ((Test-OnOrder $i) -and $null -ne $d.Days -and $d.Days -ge 0) { "$($d.Days)" } else { '' })
            Status = $script:StatusWords[$i.Status] + $(if ($i.StatusOn -and $i.Status -ne 'Waiting') { " ($([datetime]::ParseExact($i.StatusOn, 'yyyy-MM-dd', $script:Inv).ToString('dd/MM/yyyy')))" } else { '' })
            Shop = $i.Shop; OrderRef = $i.OrderRef
            Price = $(if ("$($i.Price)" -ne '') { ([double]$i.Price).ToString('0.00', $script:Inv) } else { '' })
            Paid = Get-PaidText $i
            ToPay = $(if ((Get-StillToPay $i) -gt 0) { (Get-StillToPay $i).ToString('0.00', $script:Inv) } else { '' })
            NextPay = $(if ($np = Get-NextPayment $i) { "$(Format-Money $np.Amount) on $((Get-PaymentDate $np).ToString('d MMM yyyy', $script:UK))" } else { '' })
            Moved = $(if ($i.Changes.Count) { "$($i.Changes.Count)" } else { '' })
            Link = $i.Link; Notes = $i.Notes }
    }
    Write-Csv $file @('Title', 'Kind', 'Edition', 'Release date', 'Days to go', 'Status', 'Shop', 'Order number', 'Price', 'Paid', 'Still to pay', 'Next instalment', 'Times the date moved', 'Link', 'Notes') @($rows) @('Days', 'Price', 'ToPay', 'Moved')
    Set-Status "Saved $(Get-Plural @($rows).Count 'pre-order') to $file." 'Good'
}

function Export-Calendar {
    <# An .ics file: each pre-order still to come with a known day, as an all-day event. #>
    param([string]$Path)
    $file = Get-SavePath 'Save a calendar file' 'Calendar file (.ics)|*.ics' 'Pre-orders.ics' $Path
    if (-not $file) { return }
    $esc = { param($s) "$s".Replace('\', '\\').Replace(';', '\;').Replace(',', '\,') -replace "`r?`n", '\n' }
    $stamp = (Get-Date).ToUniversalTime().ToString("yyyyMMdd'T'HHmmss'Z'")
    $lines = New-Object System.Collections.ArrayList
    foreach ($l in 'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//jason4bury//Pre-order Countdown//EN', 'CALSCALE:GREGORIAN', 'X-WR-CALNAME:Pre-orders') { [void]$lines.Add($l) }
    $n = 0
    foreach ($i in $script:Items.ToArray()) {
        if (-not (Test-OnOrder $i) -or (Get-Precision $i) -ne 'Day') { continue }
        $d = Get-ReleaseDate $i
        $title = "Out: $($i.Title)$(if ($i.Edition) { " ($($i.Edition))" })"
        $desc = (@($(if ($i.Shop) { "From $($i.Shop)" }), $(if ($i.OrderRef) { "Order $($i.OrderRef)" }), $(if ((Get-StillToPay $i) -gt 0) { "Still to pay $(Format-Money (Get-StillToPay $i))" })) | Where-Object { $_ }) -join '. '
        foreach ($l in 'BEGIN:VEVENT', "UID:$($i.Id)@pre-order-countdown", "DTSTAMP:$stamp", "DTSTART;VALUE=DATE:$($d.ToString('yyyyMMdd'))",
            "DTEND;VALUE=DATE:$($d.AddDays(1).ToString('yyyyMMdd'))", "SUMMARY:$(& $esc $title)", 'TRANSP:TRANSPARENT') { [void]$lines.Add($l) }
        if ($desc) { [void]$lines.Add("DESCRIPTION:$(& $esc $desc)") }
        if (Test-Link $i.Link) { [void]$lines.Add("URL:$($i.Link.Trim())") }
        [void]$lines.Add('END:VEVENT'); $n++
    }
    # Instalments still to come out, each as an all-day event
    $np = 0
    foreach ($i in $script:Items.ToArray()) {
        if (-not (Test-OnOrder $i)) { continue }
        foreach ($p in (Get-InstalmentList $i)) {
            if (Test-PaymentGone $p) { continue }
            $d = Get-PaymentDate $p
            $title = "Instalment: $(Format-Money $p.Amount) for $($i.Title)"
            foreach ($l in 'BEGIN:VEVENT', "UID:$($i.Id)-$($p.On)@pre-order-countdown", "DTSTAMP:$stamp", "DTSTART;VALUE=DATE:$($d.ToString('yyyyMMdd'))",
                "DTEND;VALUE=DATE:$($d.AddDays(1).ToString('yyyyMMdd'))", "SUMMARY:$(& $esc $title)", 'TRANSP:TRANSPARENT') { [void]$lines.Add($l) }
            if ($i.Shop) { [void]$lines.Add("DESCRIPTION:$(& $esc "From $($i.Shop)")") }
            [void]$lines.Add('END:VEVENT'); $np++
        }
    }
    [void]$lines.Add('END:VCALENDAR')
    [IO.File]::WriteAllText($file, (($lines -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding $false))
    $what = if ($np) { "$(Get-Plural $n 'release date') and $(Get-Plural $np 'instalment')" } else { Get-Plural $n 'release date' }
    Set-Status "Saved $what to $file. Open it with your calendar to add them." 'Good'
}

function New-BackupZip([string]$Path) {
    Save-Items
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $zip = [IO.Compression.ZipFile]::Open($Path, 'Create')
    try {
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $script:ItemsPath, 'orders.json')
        if (Test-Path -LiteralPath $script:SettingsPath) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $script:SettingsPath, 'settings.json') }
        foreach ($i in $script:Items) {
            $pic = Get-PicturePath $i.Picture
            if ($pic -and (Test-Path -LiteralPath $pic)) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $pic, "Pictures/$($i.Picture)") }
        }
    } finally { $zip.Dispose() }
}

function Save-Backup {
    param([string]$Path)
    $file = Get-SavePath 'Save a backup' 'Backup (zip)|*.zip' "$script:AppName backup $((Get-Today).ToString('yyyy-MM-dd')).zip" $Path
    if (-not $file) { return }
    New-BackupZip $file
    Set-Status "Backup saved: $file ($(Get-Plural $script:Items.Count 'pre-order'))." 'Good'
}

function Restore-Backup {
    param([string]$Path, [switch]$Yes)   # given: skip the open box (and, with -Yes, the question)
    $file = $Path
    if (-not $file) {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = 'Restore a backup'; $dlg.Filter = 'Backup (zip)|*.zip'
        if (-not $dlg.ShowDialog($script:Window)) { return }
        $file = $dlg.FileName
    }
    $zip = $null; $before = ''
    try {
        $zip = [IO.Compression.ZipFile]::OpenRead($file)
        $entry = $zip.GetEntry('orders.json')
        if (-not $entry) { [void](Show-AppMessage "That zip isn't a $script:AppName backup (it has no orders.json)." 'Restore'); return }
        $sr = New-Object IO.StreamReader $entry.Open(); $json = $sr.ReadToEnd(); $sr.Close()
        $count = @(@($json | ConvertFrom-Json) | ForEach-Object { $_ } | Where-Object { $_.Title }).Count
        if (-not $Yes -and -not (Show-AppMessage "Put back the $(Get-Plural $count 'pre-order') in this backup? What you have now ($(Get-Plural $script:Items.Count 'pre-order')) is replaced, but it's saved first in the Backups folder, just in case." 'Restore' 'Restore' 'Cancel')) { return }
        if (-not (Test-Path -LiteralPath $script:BackupsDir)) { New-Item -ItemType Directory -Path $script:BackupsDir -Force | Out-Null }
        $before = Join-Path $script:BackupsDir "Before restore $((Get-Date).ToString('yyyy-MM-dd HHmmss')).zip"
        New-BackupZip $before
        [IO.File]::WriteAllText($script:ItemsPath, $json, (New-Object Text.UTF8Encoding $false))
        foreach ($en in @($zip.Entries | Where-Object { $_.FullName -match '^Pictures/[\w.-]+\.png$' })) {
            if (-not (Test-Path -LiteralPath $script:PicturesDir)) { New-Item -ItemType Directory -Path $script:PicturesDir -Force | Out-Null }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($en, (Get-PicturePath $en.Name), $true)
            $script:PictureCache.Remove($en.Name)
        }
    } finally { if ($zip) { $zip.Dispose() } }
    Read-Items; Show-Items
    Set-Status "Restored $(Get-Plural $script:Items.Count 'pre-order'). What you had before is in $before." 'Good'
}
#endregion EXPORT

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1792" Height="1114" MinWidth="980" MinHeight="600" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <DataTemplate x:Key="RowTemplate">
      <DockPanel>
        <Border DockPanel.Dock="Left" Width="46" Height="46" CornerRadius="6" Background="{Band}" Margin="0,0,14,0" ClipToBounds="True">
          <Grid>
            <TextBlock Text="{Binding Glyph}" FontFamily="Segoe MDL2 Assets" FontSize="19" Foreground="{Accent}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            <Border CornerRadius="6" Background="{Binding Picture}"/>
          </Grid>
        </Border>
        <Border DockPanel.Dock="Right" Width="92" Margin="12,0,2,0" CornerRadius="8" Background="{Binding BigBack}" Padding="4,5">
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="{Binding Big}" Foreground="{Binding BigBrush}" FontSize="22" FontWeight="SemiBold" HorizontalAlignment="Center" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="{Binding Small}" Foreground="{Binding BigBrush}" FontSize="11" HorizontalAlignment="Center" Opacity="0.85"/>
          </StackPanel>
        </Border>
        <StackPanel DockPanel.Dock="Right" VerticalAlignment="Center" Margin="12,0,6,0" MinWidth="200">
          <TextBlock Text="{Binding WhenText}" HorizontalAlignment="Right" FontSize="13" TextTrimming="CharacterEllipsis"/>
          <TextBlock Text="{Binding DueText}" Foreground="{Binding DueBrush}" HorizontalAlignment="Right" FontSize="12" FontWeight="SemiBold" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
        </StackPanel>
        <StackPanel VerticalAlignment="Center">
          <TextBlock Text="{Binding Title}" FontWeight="SemiBold" FontSize="15" TextTrimming="CharacterEllipsis"/>
          <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
        </StackPanel>
      </DockPanel>
    </DataTemplate>
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnExport" Content="Export..." ToolTip="A spreadsheet of the list, or a calendar file of the release dates"/>
          <Button x:Name="BtnBackup" Content="Backup..." ToolTip="Save or restore everything"/>
          <Button x:Name="BtnAdd" Style="{StaticResource Accent}" Margin="0" ToolTip="Ctrl+N">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE710;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Add pre-order"/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Pre-order Countdown" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="430"/></Grid.ColumnDefinitions>

      <!-- The list -->
      <DockPanel>
        <Border x:Name="DuePanel" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,10" Margin="0,0,0,10" Visibility="Collapsed" BorderBrush="{Warn}">
          <DockPanel>
            <TextBlock DockPanel.Dock="Left" Text="&#xE787;" FontFamily="Segoe MDL2 Assets" FontSize="20" Foreground="{Accent}" VerticalAlignment="Center" Margin="0,0,12,0"/>
            <TextBlock x:Name="TxtDue" TextWrapping="Wrap" VerticalAlignment="Center" LineHeight="20"/>
          </DockPanel>
        </Border>
        <ListBox x:Name="LstTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" Margin="0,0,0,8" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
          <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          <ListBox.ItemContainerStyle>
            <Style TargetType="ListBoxItem">
              <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="15"/>
              <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
                <Border x:Name="P" Background="Transparent" CornerRadius="6" Padding="10,5,10,3" Margin="0,0,6,4">
                  <StackPanel>
                    <ContentPresenter Margin="0,0,0,4"/>
                    <Border x:Name="U" Height="3" CornerRadius="2" Background="Transparent"/>
                  </StackPanel>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
                  <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="U" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="Background" Value="{Card}"/></Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate></Setter.Value></Setter>
            </Style>
          </ListBox.ItemContainerStyle>
          <ListBox.ItemTemplate><DataTemplate>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="{Binding Name}"/>
              <TextBlock Text="{Binding Count}" FontSize="12" FontWeight="Normal" Foreground="{Ink}" Opacity="0.7" VerticalAlignment="Center" Margin="6,1,0,0"/>
            </StackPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <TextBlock Text="Kind" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,8,0"/>
            <ComboBox x:Name="CmbKind" Width="140" Margin="0"/>
          </StackPanel>
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only pre-orders with these words (title, edition, shop, order number and notes)"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>
        <Border Style="{StaticResource Card}" Padding="8">
          <Grid>
            <StackPanel x:Name="EmptyPanel" Margin="12,10" Visibility="Collapsed">
              <TextBlock x:Name="TxtEmpty" Foreground="{Soft}" TextWrapping="Wrap"/>
              <StackPanel x:Name="EmptyButtons" Orientation="Horizontal" Margin="0,14,0,0">
                <Button x:Name="BtnEmptyAdd" Content="Add a pre-order" Style="{StaticResource Accent}"/>
              </StackPanel>
            </StackPanel>
            <ListBox x:Name="LstItems" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     ItemTemplate="{StaticResource RowTemplate}" VirtualizingPanel.ScrollUnit="Pixel"/>
          </Grid>
        </Border>
      </DockPanel>

      <!-- Details -->
      <Border Grid.Column="2" Style="{StaticResource Card}">
        <Grid Margin="18,14,8,14">
          <TextBlock x:Name="TxtPick" Text="Pick a pre-order to see its countdown, the order details and any date changes." Foreground="{Soft}" TextWrapping="Wrap" Margin="0,0,10,0"/>
          <ScrollViewer x:Name="DetailPanel" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
            <StackPanel Margin="0,0,10,0">
              <DockPanel>
                <Border DockPanel.Dock="Left" Width="96" Height="96" CornerRadius="8" Background="{Band}" Margin="0,0,14,0" ClipToBounds="True">
                  <Grid>
                    <TextBlock x:Name="DtGlyph" FontFamily="Segoe MDL2 Assets" FontSize="36" Foreground="{Accent}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    <Image x:Name="DtPicture" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"/>
                  </Grid>
                </Border>
                <StackPanel VerticalAlignment="Center">
                  <TextBlock x:Name="DtTitle" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap"/>
                  <TextBlock x:Name="DtKind" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,2,0,0"/>
                </StackPanel>
              </DockPanel>
              <Border CornerRadius="8" Background="{Band}" Padding="14,10" Margin="0,14,0,0">
                <DockPanel>
                  <StackPanel DockPanel.Dock="Right" Margin="12,0,0,0" VerticalAlignment="Center" MinWidth="70">
                    <TextBlock x:Name="DtBig" FontSize="32" FontWeight="SemiBold" HorizontalAlignment="Center"/>
                    <TextBlock x:Name="DtSmall" FontSize="12" HorizontalAlignment="Center"/>
                  </StackPanel>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock x:Name="DtWhen" FontWeight="SemiBold" TextWrapping="Wrap"/>
                    <TextBlock x:Name="DtDue" FontWeight="SemiBold" FontSize="13" Margin="0,3,0,0" TextWrapping="Wrap"/>
                  </StackPanel>
                </DockPanel>
              </Border>
              <WrapPanel Margin="0,12,0,0">
                <Button x:Name="BtnEdit" Content="Change..." Margin="0,0,6,6" ToolTip="Change the details or the release date (Enter)"/>
                <Button x:Name="BtnSent" Content="On its way" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="The shop has sent it"/>
                <Button x:Name="BtnArrived" Content="Arrived" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="It's here: moves it to the Arrived tab"/>
                <Button x:Name="BtnCancelled" Content="Cancelled" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="You cancelled the order: moves it to the Cancelled tab"/>
                <Button x:Name="BtnBack" Content="Back on order" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Put it back on the list"/>
                <Button x:Name="BtnRemove" Content="Remove" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Take it off the list for good (Delete)"/>
              </WrapPanel>
              <TextBlock Text="The order" Style="{StaticResource Section}"/>
              <TextBlock x:Name="DtFacts" TextWrapping="Wrap" LineHeight="22"/>
              <WrapPanel x:Name="LinkRow" Margin="0,8,0,0">
                <Button x:Name="BtnOpenLink" Content="Open link" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnCopyRef" Content="Copy order number" Style="{StaticResource Small}" Margin="0,0,6,6"/>
              </WrapPanel>
              <StackPanel x:Name="PaymentsPanel">
                <TextBlock x:Name="PaymentsHead" Text="Instalments" Style="{StaticResource Section}"/>
                <TextBlock x:Name="DtPayments" TextWrapping="Wrap" LineHeight="21"/>
              </StackPanel>
              <StackPanel x:Name="ChangesPanel">
                <TextBlock x:Name="ChangesHead" Text="Release date changes" Style="{StaticResource Section}"/>
                <TextBlock x:Name="DtChanges" TextWrapping="Wrap" LineHeight="21"/>
              </StackPanel>
              <StackPanel x:Name="NotesPanel">
                <TextBlock Text="Notes" Style="{StaticResource Section}"/>
                <TextBlock x:Name="DtNotes" TextWrapping="Wrap" LineHeight="21"/>
              </StackPanel>
            </StackPanel>
          </ScrollViewer>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function New-Row($Item) {
    <# What one line of the list shows. #>
    $d = Get-DueInfo $Item
    $info = New-Object System.Collections.ArrayList
    [void]$info.Add($(if ($Item.Edition) { "$($Item.Kind)  ·  $($Item.Edition)" } else { $Item.Kind }))
    if ($Item.Shop) { [void]$info.Add($Item.Shop) }
    if ("$($Item.Price)" -ne '') { [void]$info.Add((Format-Money $Item.Price)) }
    if ((Get-StillToPay $Item) -gt 0 -and $Item.Paid -ne 'No') { [void]$info.Add("$(Format-Money (Get-StillToPay $Item)) to pay") }
    $np = Get-NextPayment $Item
    if ($np) { [void]$info.Add("next payment $(Format-Money $np.Amount) on $((Get-PaymentDate $np).ToString('d MMM', $script:UK))") }
    if ($Item.Changes.Count) { [void]$info.Add("date moved $(if ($Item.Changes.Count -eq 1) { 'once' } elseif ($Item.Changes.Count -eq 2) { 'twice' } else { "$($Item.Changes.Count) times" })") }
    $tone = $d.Tone
    $big = switch ($tone) { 'Warn' { 'Warn' } 'Accent' { 'AccentInk' } 'Good' { 'Good' } default { 'Ink' } }
    return [pscustomobject]@{
        Item = $Item; Title = $Item.Title; Glyph = [string]$script:Kinds[$Item.Kind]; Picture = Get-PictureBrush $Item.Picture; Info = ($info -join '  ·  ')
        WhenText = Get-ReleaseText $Item -Short; DueText = $d.Text; DueBrush = Get-Brush $tone
        Big = $d.Big; Small = $d.Small; BigBrush = Get-Brush $big; BigBack = Get-Brush $(if ($tone -eq 'Accent') { 'Accent' } else { 'Band' })
        Sort = Get-SortDate $Item; Late = $d.Late; Due = $d.Due
    }
}

function Test-InTab($Item, [string]$Tab) {
    switch ($Tab) {
        'Order' { return (Test-OnOrder $Item) }
        'Arrived' { return ($Item.Status -eq 'Arrived') }
        'Cancelled' { return ($Item.Status -eq 'Cancelled') }
        default { return $true }
    }
}

function Update-KindList {
    $ui = $script:UI
    $keep = [string]$ui.CmbKind.SelectedItem
    $script:KindLoading = $true
    $ui.CmbKind.Items.Clear()
    [void]$ui.CmbKind.Items.Add('All kinds')
    foreach ($k in $script:Kinds.Keys) { if (@($script:Items | Where-Object { $_.Kind -eq $k }).Count) { [void]$ui.CmbKind.Items.Add($k) } }
    $ui.CmbKind.SelectedItem = if ($keep -and $ui.CmbKind.Items.Contains($keep)) { $keep } else { 'All kinds' }
    $script:KindLoading = $false
}

function Get-DueLine {
    <# The banner's lines: out today and soon, due this month, out but not arrived, and still to pay for what's soon. #>
    $lines = New-Object System.Collections.ArrayList
    $on = @($script:Items.ToArray() | Where-Object { Test-OnOrder $_ })
    $soon = @($on | Where-Object { (Get-DueInfo $_).Due -and (Get-Precision $_) -eq 'Day' } | Sort-Object { Get-SortDate $_ }, Title)
    foreach ($i in ($soon | Select-Object -First 5)) {
        $d = Get-DueInfo $i
        $when = if ($d.Days -eq 0) { 'is out today' } elseif ($d.Days -eq 1) { "is out tomorrow, $((Get-ReleaseDate $i).ToString('dddd', $script:UK))" } else { "is out on $((Get-ReleaseDate $i).ToString('dddd d MMMM', $script:UK)), in $($d.Days) days" }
        $t = "$($i.Title) $when."
        $pay = Get-StillToPay $i
        if ($pay -gt 0) { $t += " Still to pay: $(Format-Money $pay)." }
        [void]$lines.Add($t)
    }
    if ($soon.Count -gt 5) { [void]$lines.Add("And $($soon.Count - 5) more out soon.") }
    # Instalments coming out within the warning time
    $t0 = Get-Today; $warn = Get-WarnDays
    $due = @(foreach ($i in $on) { foreach ($p in (Get-InstalmentList $i)) { $pd = Get-PaymentDate $p; if ($pd -ge $t0 -and ($pd - $t0).Days -le $warn) { [pscustomobject]@{ I = $i; P = $p; D = $pd } } } }) | Sort-Object D
    foreach ($x in @($due | Select-Object -First 4)) { [void]$lines.Add("An instalment of $(Format-Money $x.P.Amount) for $($x.I.Title) comes out $(Format-PaymentWhen $x.P).") }
    if (@($due).Count -gt 4) { [void]$lines.Add("And $(@($due).Count - 4) more instalments soon.") }
    $month = @($on | Where-Object { (Get-Precision $_) -eq 'Month' -and (Get-DueInfo $_).Due } | ForEach-Object { $_.Title })
    if ($month.Count) { [void]$lines.Add("Due this month (no day yet): $($month -join ', ').") }
    $late = @($on | Where-Object { (Get-DueInfo $_).Late } | Sort-Object { Get-SortDate $_ })
    if ($late.Count) {
        $names = @($late | Select-Object -First 4 | ForEach-Object { $d = Get-DueInfo $_; if ($null -ne $d.Days) { "$($_.Title) ($(Get-Plural (-$d.Days) 'day') ago)" } else { $_.Title } })
        $more = if ($late.Count -gt 4) { " and $($late.Count - 4) more" } else { '' }
        [void]$lines.Add("Out but not arrived yet: $($names -join ', ')$more. Press Arrived when it comes, or On its way once it's sent.")
    }
    return , $lines
}

function Show-Items {
    <# Rebuilds the list, the tabs, the summary and the banner, and keeps the same pre-order picked. #>
    param($Select)
    $ui = $script:UI
    if (-not $ui) { return }
    if (-not $Select -and $ui.LstItems.SelectedItem) { $Select = $ui.LstItems.SelectedItem.Item }
    Update-KindList
    $kind = if ($ui.CmbKind.SelectedIndex -gt 0) { [string]$ui.CmbKind.SelectedItem } else { '' }
    $words = @($ui.TxtFind.Text.Trim().ToLowerInvariant() -split '\s+' | Where-Object { $_ })
    $pass = {
        param($i)
        if ($kind -and $i.Kind -ne $kind) { return $false }
        if ($words.Count) {
            $t = (@($i.Title, $i.Kind, $i.Edition, $i.Shop, $i.OrderRef, $i.Notes) -join ' ').ToLowerInvariant()
            foreach ($w in $words) { if (-not $t.Contains($w)) { return $false } }
        }
        return $true
    }
    $base = @($script:Items.ToArray() | Where-Object { & $pass $_ })
    $keys = @(@('Order', 'On order'), @('Arrived', 'Arrived'), @('Cancelled', 'Cancelled'), @('All', 'Everything'))
    $tabs = foreach ($t in $keys) { [pscustomobject]@{ Key = $t[0]; Name = $t[1]; Count = @($base | Where-Object { Test-InTab $_ $t[0] }).Count } }
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = @($tabs)
    $ui.LstTabs.SelectedItem = @($tabs | Where-Object { $_.Key -eq $script:Tab })[0]
    $script:TabsLoading = $false
    $rows = @(foreach ($i in $base) { if (Test-InTab $i $script:Tab) { New-Row $i } })
    $rows = @(switch ($script:Tab) {
        'Arrived' { $rows | Sort-Object { $_.Item.StatusOn }, Title -Descending }
        'Cancelled' { $rows | Sort-Object { $_.Item.StatusOn } -Descending }
        default { $rows | Sort-Object Sort, Title }
    })
    $script:Loading = $true
    $ui.LstItems.ItemsSource = $rows
    $pick = @($rows | Where-Object { $Select -and $_.Item -eq $Select })[0]
    if ($pick) { $ui.LstItems.SelectedItem = $pick; $ui.LstItems.ScrollIntoView($pick) }
    $script:Loading = $false
    # Summary
    $on = @($script:Items.ToArray() | Where-Object { Test-OnOrder $_ })
    $parts = @("$($on.Count) on order")
    $next = @($on | Where-Object { (Get-Precision $_) -eq 'Day' -and (Get-ReleaseDate $_) -ge (Get-Today) } | Sort-Object { Get-SortDate $_ }) | Select-Object -First 1
    if ($next) { $d = Get-DueInfo $next; $parts += "next: $($next.Title), $(if ($d.Days -eq 0) { 'today' } else { "$((Get-ReleaseDate $next).ToString('d MMM', $script:UK)) ($($d.Text.Substring(4)))" })" }
    $total = 0.0; $toPay = 0.0; foreach ($i in $on) { $total += Get-Number $i.Price; $toPay += Get-StillToPay $i }
    if ($total -gt 0) { $parts += "$(Format-Money $total) on order" + $(if ($toPay -gt 0) { ", $(Format-Money $toPay) still to pay" } else { ', all paid' }) }
    $ui.TxtSummary.Text = $parts -join '  ·  '
    # Banner
    $lines = Get-DueLine
    if ($lines.Count) { $ui.TxtDue.Text = $lines -join "`n"; $ui.DuePanel.Visibility = 'Visible' } else { $ui.DuePanel.Visibility = 'Collapsed' }
    # Empty list (the empty list sits on top of the message, so it's hidden too, or it would catch the clicks meant for its button)
    $ui.EmptyPanel.Visibility = if ($rows.Count) { 'Collapsed' } else { 'Visible' }
    $ui.LstItems.Visibility = if ($rows.Count) { 'Visible' } else { 'Collapsed' }
    $ui.EmptyButtons.Visibility = if ($script:Items.Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtEmpty.Text = if (-not $script:Items.Count) { "Nothing on the list yet. Add the things you've pre-ordered, with their release dates, and they'll count down here." }
        elseif ($words.Count -or $kind) { 'Nothing matches. Clear empties the find box; Kind > All kinds shows every kind.' }
        elseif ($script:Tab -eq 'Order') { 'Nothing on order just now. Arrived shows what has come.' }
        elseif ($script:Tab -eq 'Arrived') { 'Nothing has arrived yet. Pick a pre-order and press Arrived when it comes.' }
        elseif ($script:Tab -eq 'Cancelled') { 'Nothing cancelled.' }
        else { 'Nothing here.' }
    Show-Detail
}

function Get-SelectedItem { $r = $script:UI.LstItems.SelectedItem; if ($r) { return $r.Item } else { return $null } }

function Show-Detail {
    $ui = $script:UI
    $i = Get-SelectedItem
    $ui.DetailPanel.Visibility = if ($i) { 'Visible' } else { 'Collapsed' }
    $ui.TxtPick.Visibility = if ($i) { 'Collapsed' } else { 'Visible' }
    if (-not $i) { return }
    $ui.DtGlyph.Text = [string]$script:Kinds[$i.Kind]
    $ui.DtPicture.Source = Get-PictureImage $i.Picture
    $ui.DtTitle.Text = $i.Title
    $ui.DtKind.Text = (@($i.Kind, $i.Edition, $script:StatusWords[$i.Status]) | Where-Object { $_ }) -join '  ·  '
    $d = Get-DueInfo $i
    $ui.DtWhen.Text = "Release date: $(Get-ReleaseText $i)"
    $ui.DtDue.Text = $d.Text; $ui.DtDue.Foreground = Get-Brush $d.Tone
    $ui.DtBig.Text = $d.Big; $ui.DtSmall.Text = $d.Small
    $tone = if ($d.Tone -eq 'Soft') { 'Ink' } else { $d.Tone }
    $ui.DtBig.Foreground = Get-Brush $tone; $ui.DtSmall.Foreground = Get-Brush $tone
    # Buttons for what can happen next
    $ui.BtnSent.Visibility = if ($i.Status -eq 'Waiting') { 'Visible' } else { 'Collapsed' }
    $ui.BtnArrived.Visibility = if (Test-OnOrder $i) { 'Visible' } else { 'Collapsed' }
    $ui.BtnCancelled.Visibility = if (Test-OnOrder $i) { 'Visible' } else { 'Collapsed' }
    $ui.BtnBack.Visibility = if (Test-OnOrder $i) { 'Collapsed' } else { 'Visible' }
    $ui.BtnBack.Content = if ($i.Status -eq 'Dispatched') { 'Not sent yet' } else { 'Back on order' }
    if ($i.Status -eq 'Dispatched') { $ui.BtnBack.Visibility = 'Visible' }
    # The order
    $facts = @(
        $(if ($i.Shop) { "Shop: $($i.Shop)" }),
        $(if ($i.OrderRef) { "Order number: $($i.OrderRef)" }),
        $(if ("$($i.Price)" -ne '') { "Price: $(Format-Money $i.Price)" }),
        "Paid: $(Get-PaidText $i)$(if ((Get-StillToPay $i) -gt 0 -and $i.Paid -ne 'No') { ", $(Format-Money (Get-StillToPay $i)) still to pay" })",
        $(if ($i.Link) { "Link: $($i.Link)" }),
        "Added to the list: $([datetime]::ParseExact($i.Added, 'yyyy-MM-dd', $script:Inv).ToString('d MMMM yyyy', $script:UK))") | Where-Object { $_ }
    $ui.DtFacts.Text = $facts -join "`n"
    $ui.BtnOpenLink.Visibility = if (Test-Link $i.Link) { 'Visible' } else { 'Collapsed' }
    $ui.BtnCopyRef.Visibility = if ($i.OrderRef) { 'Visible' } else { 'Collapsed' }
    $ui.LinkRow.Visibility = if ((Test-Link $i.Link) -or $i.OrderRef) { 'Visible' } else { 'Collapsed' }
    # Instalments, oldest first
    $plist = @(Get-InstalmentList $i)
    if ($plist.Count) {
        $ui.PaymentsHead.Text = "Instalments ($(@($plist | Where-Object { Test-PaymentGone $_ }).Count) of $($plist.Count) paid)"
        $ui.DtPayments.Text = (@($plist | ForEach-Object {
                    $mark = if (Test-PaymentGone $_) { [char]0x2713 } else { [char]0x25CB }
                    $left = if (Test-PaymentGone $_) { 'paid' } else { $n = ((Get-PaymentDate $_) - (Get-Today)).Days; if ($n -eq 1) { 'tomorrow' } else { "in $n days" } }
                    "$mark  $((Get-PaymentDate $_).ToString('ddd d MMM yyyy', $script:UK))   $(Format-Money $_.Amount)   ($left)" })) -join "`n"
        $ui.PaymentsPanel.Visibility = 'Visible'
    } else { $ui.PaymentsPanel.Visibility = 'Collapsed' }
    # Date changes, newest first
    if ($i.Changes.Count) {
        $ui.ChangesHead.Text = "Release date changes ($($i.Changes.Count))"
        $ui.DtChanges.Text = (@($i.Changes.ToArray()) | Sort-Object On -Descending | ForEach-Object {
                $when = [datetime]::MinValue
                $on = if ([datetime]::TryParseExact($_.On, 'yyyy-MM-dd', $script:Inv, 'None', [ref]$when)) { $when.ToString('d MMM yyyy', $script:UK) } else { $_.On }
                "$($on): $($_.From)  $([char]0x2192)  $($_.To)" }) -join "`n"
        $ui.ChangesPanel.Visibility = 'Visible'
    } else { $ui.ChangesPanel.Visibility = 'Collapsed' }
    $ui.DtNotes.Text = $i.Notes
    $ui.NotesPanel.Visibility = if ($i.Notes) { 'Visible' } else { 'Collapsed' }
}

function Save-AndShow($Item, [string]$Message) {
    Save-Items
    # Keep it picked: move to Everything when it's no longer on this tab.
    if ($Item -and -not (Test-InTab $Item $script:Tab)) { $script:Tab = 'All' }
    Show-Items -Select $Item
    if ($Message) { Set-Status $Message 'Good' }
}

function Add-PreOrder {
    $new = Show-EditItem
    if (-not $new) { return }
    $script:Items.Add($new)
    Save-AndShow $new "Added $($new.Title)."
}
function Edit-PreOrder {
    $i = Get-SelectedItem; if (-not $i) { return }
    $n = $i.Changes.Count
    if (Show-EditItem $i) { Save-AndShow $i $(if ($i.Changes.Count -gt $n) { "Saved $($i.Title). The release date moved: $($i.Changes[$i.Changes.Count - 1].From) to $($i.Changes[$i.Changes.Count - 1].To)." } else { "Saved $($i.Title)." }) }
}
function Remove-PreOrder {
    $i = Get-SelectedItem; if (-not $i) { return }
    if (-not (Show-AppMessage "Take $($i.Title) off the list for good? (Cancelled keeps it on the Cancelled tab instead; a backup can bring it back.)" 'Remove' 'Remove' 'Cancel')) { return }
    [void]$script:Items.Remove($i)
    Save-Items; Remove-PictureFile $i.Picture; Show-Items
    Set-Status "Removed $($i.Title)."
}
function Set-ItemStatus([string]$Status) {
    $i = Get-SelectedItem; if (-not $i) { return }
    $i.Status = $Status; $i.StatusOn = (Get-Today).ToString('yyyy-MM-dd')
    $m = switch ($Status) { 'Dispatched' { "$($i.Title) is on its way." } 'Arrived' { "$($i.Title) has arrived. Enjoy it!" } 'Cancelled' { "$($i.Title): order cancelled." } default { "$($i.Title) is back on order." } }
    Save-AndShow $i $m
}

function Show-MenuOn([Windows.Controls.Button]$Button, [object[]]$Items) {
    <# A small menu under a button: pairs of 'Text', { action }. #>
    $menu = New-Object Windows.Controls.ContextMenu
    $menu.Resources = New-MenuResource $Button
    for ($n = 0; $n -lt $Items.Count; $n += 2) {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $Items[$n]; $mi.Tag = $Items[$n + 1]
        $mi.Add_Click({ $a = $this.Tag; Invoke-Safely { & $a } })
        [void]$menu.Items.Add($mi)
    }
    $menu.PlacementTarget = $Button; $menu.Placement = 'Bottom'
    $menu.IsOpen = $true
}
#endregion SCREEN


# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
$script:StartLook = $script:Settings.Look
$script:Tab = 'Order'
try {
    Read-Items
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $area = [Windows.SystemParameters]::WorkArea
    # Opens at 1792 x 1114 (Jason's size: every box shows in full), smaller only on a smaller screen.
    $window.Width  = [Math]::Min($area.Width, 1792)
    $window.Height = [Math]::Min($area.Height, 1114)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 900 -and $ht -ge 500 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnExport', 'BtnBackup', 'BtnAdd', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'DuePanel', 'TxtDue', 'LstTabs', 'CmbKind',
                   'BtnClearFind', 'TxtFind', 'TxtFindHint', 'EmptyPanel', 'TxtEmpty', 'EmptyButtons', 'BtnEmptyAdd', 'LstItems', 'TxtPick', 'DetailPanel',
                   'DtGlyph', 'DtPicture', 'DtTitle', 'DtKind', 'DtWhen', 'DtDue', 'DtBig', 'DtSmall', 'BtnEdit', 'BtnSent', 'BtnArrived', 'BtnCancelled', 'BtnBack', 'BtnRemove',
                   'DtFacts', 'LinkRow', 'BtnOpenLink', 'BtnCopyRef', 'PaymentsPanel', 'PaymentsHead', 'DtPayments', 'ChangesPanel', 'ChangesHead', 'DtChanges', 'NotesPanel', 'DtNotes') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Pre-Order-Countdown.png'

    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.BtnAdd.Add_Click({ Invoke-Safely { Add-PreOrder } })
    $ui.BtnEmptyAdd.Add_Click({ Invoke-Safely { Add-PreOrder } })
    $ui.BtnExport.Add_Click({ Show-MenuOn $ui.BtnExport @('The list (spreadsheet)...', { Export-ItemsCsv }, 'Release dates for your calendar (.ics)...', { Export-Calendar }) })
    $ui.BtnBackup.Add_Click({ Show-MenuOn $ui.BtnBackup @('Save a backup (zip)...', { Save-Backup }, 'Restore a backup...', { Restore-Backup }) })
    $ui.LstTabs.Add_SelectionChanged({ if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }; $script:Tab = $ui.LstTabs.SelectedItem.Key; Invoke-Safely { Show-Items } })
    $ui.CmbKind.Add_SelectionChanged({ if (-not $script:KindLoading -and $script:UI) { Invoke-Safely { Show-Items } } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; $ui.TxtFind.Focus() | Out-Null })
    $ui.TxtFind.Add_TextChanged({ $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; Invoke-Safely { Show-Items } })
    $ui.LstItems.Add_SelectionChanged({ if (-not $script:Loading) { Invoke-Safely { Show-Detail } } })
    $ui.LstItems.Add_MouseDoubleClick({ Invoke-Safely { Edit-PreOrder } })
    $ui.LstItems.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; Invoke-Safely { Edit-PreOrder } } elseif ($e.Key -eq 'Delete') { $e.Handled = $true; Invoke-Safely { Remove-PreOrder } } })
    $ui.BtnEdit.Add_Click({ Invoke-Safely { Edit-PreOrder } })
    $ui.BtnRemove.Add_Click({ Invoke-Safely { Remove-PreOrder } })
    $ui.BtnSent.Add_Click({ Invoke-Safely { Set-ItemStatus 'Dispatched' } })
    $ui.BtnArrived.Add_Click({ Invoke-Safely { Set-ItemStatus 'Arrived' } })
    $ui.BtnCancelled.Add_Click({ Invoke-Safely { Set-ItemStatus 'Cancelled' } })
    $ui.BtnBack.Add_Click({ Invoke-Safely { Set-ItemStatus 'Waiting' } })
    $ui.BtnOpenLink.Add_Click({ $i = Get-SelectedItem; if ($i) { Open-Link $i.Link } })
    $ui.BtnCopyRef.Add_Click({ $i = Get-SelectedItem; if ($i -and $i.OrderRef) { try { [Windows.Clipboard]::SetText($i.OrderRef); Set-Status "Copied the order number $($i.OrderRef)." 'Good' } catch { Set-Status "Couldn't copy: $($_.Exception.Message)" 'Bad' } } })
    $window.Add_PreviewKeyDown({
            param($s, $e)
            $ctrl = [Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Control
            if ($ctrl -and $e.Key -eq 'N') { $e.Handled = $true; Invoke-Safely { Add-PreOrder } }
            elseif ($ctrl -and $e.Key -eq 'F') { $e.Handled = $true; $ui.TxtFind.Focus() | Out-Null; $ui.TxtFind.SelectAll() }
            elseif ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help }
        })

    $window.Add_ContentRendered({
            Invoke-Safely {
                if ($script:Items.Count -and -not @($script:Items.ToArray() | Where-Object { Test-OnOrder $_ }).Count) { $script:Tab = 'All' }
                Show-Items
                if ($env:POC_TEST_HOOK) { . $env:POC_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
