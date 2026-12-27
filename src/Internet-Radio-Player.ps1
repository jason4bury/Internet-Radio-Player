<#
.SYNOPSIS
    Internet Radio Player - Listen to thousands of free internet radio stations, from the BBC to the other side of the world.

.DESCRIPTION
    PowerShell/WPF tool for listening to internet radio stations.

    Finds stations in the free radio-browser.info station list (the popular UK stations, BBC
    ones included, are a click away; any other country, name or kind of music can be searched),
    plays them through Windows' own media player (no extra codecs or programs), keeps your
    favourites, shows what's on now (the song from the stream, and for BBC stations the programme
    too) with a list of the songs you've heard, and has a sleep timer.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Internet Radio Player v<version>\" release folders, their zips and
                                        "Internet Radio Player.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\Internet Radio Player

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Internet Radio Player v<version>".
$script:AppName     = 'Internet Radio Player'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for listening to internet radio stations'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Internet-Radio-Player'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Internet-Radio-Player'   # taskbar ID; the shortcut made by New-InternetRadioPlayerShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Internet Radio Player v<version>\ (or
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
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir       = Get-DataDir
$script:SettingsPath  = Join-Path $script:DataDir 'settings.json'
$script:LogPath       = Join-Path $script:DataDir "$($script:AppName).log"
$script:FavPath       = Join-Path $script:DataDir 'favourites.json'    # your favourite stations, in your order
$script:RecentPath    = Join-Path $script:DataDir 'recent.json'        # stations played lately, newest first
$script:HeardPath     = Join-Path $script:DataDir 'songs-heard.json'   # songs the stations said they were playing
$script:CacheDir      = Join-Path $script:DataDir 'Station list'       # the UK list and the countries, so they're there at once
$script:LogoDir       = Join-Path $script:DataDir 'Logos'              # station logos, fetched once
foreach ($d in $script:DataDir, $script:CacheDir, $script:LogoDir) { if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

# Where the station list and the BBC's now-playing data come from (tests point these at a stand-in server).
$script:ApiOverride = $env:INTERNET_RADIO_PLAYER_API
$script:BbcBase     = if ($env:INTERNET_RADIO_PLAYER_BBC) { $env:INTERNET_RADIO_PLAYER_BBC.TrimEnd('/') } else { 'https://rms.api.bbc.co.uk' }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { Write-Verbose 'TLS 1.2 already on' }

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen BitmapImage for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppIcon {
    <# The window icon as a BitmapFrame of the whole .ico, so the taskbar gets its big, solid sizes. #>
    $path = Join-Path $script:AssetsDir 'Internet-Radio-Player.ico'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $dec = New-Object Windows.Media.Imaging.IconBitmapDecoder ((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad')
        return ($dec.Frames | Sort-Object { $_.PixelWidth } -Descending | Select-Object -First 1)
    } catch { return (Get-AssetImage 'Internet-Radio-Player.ico') }
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look = 'Light'
        Volume = '70'
        Muted = 'False'
        LastStation = ''         # the Id of the station played last
        PlayOnStart = 'False'    # play the last station when the app opens
        Tab = ''                 # the list showing when the app was closed
        Pick = 'All'             # the quick pick on the UK list (BBC, Pop ...)
        SearchCountry = ''       # what Search the world looked for last
        SearchName = ''
        SearchGenre = ''
        Window = ''              # where the window was last: left,top,width,height,maximised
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
#  Look: Light, Dark or System (follow Windows). Used from the next start.
#  Olive with an amber glow, like the dial of an old radio.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no Windows look setting saved: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:Palette = if ($script:Dark) {
    @{ Page = '#13150D'; Card = '#1B1E13'; Line = '#33382A'; ScrollThumb = '#33382A'; Ink = '#EEF0E4'; Soft = '#A3A890'; Accent = '#A9BD6A'; AccentInk = '#13150D'
       Field = '#10120B'; Hover = '#25291B'; Select = '#363E25'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#FF7A7A'; Band = '#171A10'
       Gold = '#FFB300'; Dial = '#0D0F08'; DialLine = '#2C3122'; DialInk = '#F6F1DE'; DialSoft = '#A9AC90'; Glow = '#FFB300' }
} else {
    @{ Page = '#F6F5EF'; Card = '#FFFFFF'; Line = '#DEDCCD'; ScrollThumb = '#8B8D77'; Ink = '#1F2214'; Soft = '#5E6248'; Accent = '#556B2F'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Hover = '#EFEEE4'; Select = '#E2E4CF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Band = '#EFEDE2'
       Gold = '#B07A00'; Dial = '#2A3119'; DialLine = '#2A3119'; DialInk = '#F6F1DE'; DialSoft = '#BDC0A2'; Glow = '#FFB300' }
}
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('IrDwm' -as [type])) { Add-Type -Namespace '' -Name 'IrDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][IrDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...). #>
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}

# Shared styles: rounded buttons (normal and accent), slim scroll bars, sliders, text boxes,
# tick boxes, drop-down lists and list rows.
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
    <Style x:Key="SmallAccent" TargetType="Button" BasedOn="{StaticResource Accent}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="10,7"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="14"/>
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
    <Style x:Key="SlFill" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Grid Background="Transparent"><Border Height="5" CornerRadius="2.5" Background="{Accent}" VerticalAlignment="Center"/></Grid></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlRest" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Grid Background="Transparent"><Border Height="5" CornerRadius="2.5" Background="{Line}" VerticalAlignment="Center"/></Grid></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse x:Name="E" Width="15" Height="15" Fill="{Card}" Stroke="{Accent}" StrokeThickness="3"/>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="E" Property="Fill" Value="{Accent}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="IsMoveToPointEnabled" Value="True"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Track x:Name="PART_Track" Height="20">
          <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource SlFill}" Command="Slider.DecreaseLarge"/></Track.DecreaseRepeatButton>
          <Track.Thumb><Thumb Style="{StaticResource SlThumb}"/></Track.Thumb>
          <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource SlRest}" Command="Slider.IncreaseLarge"/></Track.IncreaseRepeatButton>
        </Track>
      </ControlTemplate></Setter.Value></Setter>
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
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="9,0,0,0" VerticalAlignment="Center"/>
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
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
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
    <Style TargetType="ToolTip">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="DialIcon" TargetType="Button">
      <Setter Property="Foreground" Value="{DialInk}"/><Setter Property="Background" Value="Transparent"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="16"/><Setter Property="Padding" Value="9,8"/><Setter Property="Margin" Value="0,0,4,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="#22FFFFFF"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="B" Property="Background" Value="#33FFFFFF"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.94" ScaleY="0.94"/></Setter.Value></Setter></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="GlowButton" TargetType="Button">
      <Setter Property="Foreground" Value="#1B1500"/><Setter Property="Background" Value="{Glow}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="18,9"/><Setter Property="Margin" Value="0,0,8,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" CornerRadius="20" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.9"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.75"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Tabs" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="15"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="P" Background="Transparent" CornerRadius="6" Padding="10,5,10,3" Margin="0,0,6,4">
          <StackPanel><ContentPresenter Margin="0,0,0,4"/><Border x:Name="U" Height="3" CornerRadius="2" Background="Transparent"/></StackPanel>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="U" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="Background" Value="{Card}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Chips" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="P" Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="13" Padding="11,3,11,4" Margin="0,0,6,6">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="P" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="BorderBrush" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/></Trigger>
        </ControlTemplate.Triggers>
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
    <DockPanel x:Name="MsgInputRow" Margin="0,12,0,0" Visibility="Collapsed">
      <Button x:Name="MsgClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="MsgInput" Height="34"/>
    </DockPanel>
    <WrapPanel x:Name="MsgPicks" Margin="0,8,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; $w.Close() })
    $no.Add_Click({ $w.Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Read-AppText {
    <# Asks for a line of text, with optional quick picks (earlier answers) under the box.
       Returns it, or $null when cancelled. #>
    param([string]$Text, [string]$Title = $script:AppName, [string]$Value = '', [string]$YesText = 'OK', [string[]]$Picks = @(),
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $w.FindName('MsgInputRow').Visibility = 'Visible'
    $box = $w.FindName('MsgInput'); $box.Text = $Value
    $clear = $w.FindName('MsgClear')
    $clear.IsEnabled = [bool]$Value
    $box.Add_TextChanged({ $clear.IsEnabled = [bool]$box.Text })
    $clear.Add_Click({ $box.Text = ''; [void]$box.Focus() })
    if ($Picks.Count) {
        $wrap = $w.FindName('MsgPicks'); $wrap.Visibility = 'Visible'
        foreach ($p in $Picks) {
            $b = New-Object Windows.Controls.Button
            $b.Content = $p; $b.Style = $w.FindResource('Small'); $b.Margin = '0,0,6,6'; $b.Tag = $p
            $b.Add_Click({ $box.Text = $this.Tag; [void]$box.Focus(); $box.SelectAll() })
            [void]$wrap.Children.Add($b)
        }
    }
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText; $no.Content = 'Cancel'
    $script:MsgAnswer = $null
    $yes.Add_Click({ $script:MsgAnswer = $box.Text; $w.Close() })
    $no.Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ [void]$box.Focus(); $box.SelectAll() })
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
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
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
'@.Replace('STYLES', $script:Styles)

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Internet-Radio-Player.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and data: $script:DataDir"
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
Internet Radio Player plays radio stations over the internet: the BBC and the other UK stations, and tens of thousands more from all over the world. The stations come from radio-browser.info, a free list of stations kept up to date by its users. It plays them through Windows' own media player, so there's nothing else to install.
## Finding a station
- UK stations shows the most popular stations in the UK, BBC ones included. The quick picks above the list (BBC, Pop, Rock, Dance, News and talk ..., and the decades from 60s to 00s) show just that kind of station.
- Refresh gets the list again; it's kept for a day so it's there at once when the app opens.
- Search the world finds stations anywhere: type part of a name, a kind of music (such as jazz or 80s), pick a country, or any mix of the three, then press Search (or Enter). Clear empties a box.
- The Find box above the list shows only the stations in that list with all the words you type (name, kind of music, country or language); Clear empties it.
- Hover over a station for more about it. Station's website opens its own web page.

=== Playing
## Playing a station
- Double-click a station (or pick it and press Play) to start it. Play and Stop start and stop the radio.
- The slider sets how loud it is and the speaker button turns the sound off and on.
- The keyboard's media keys work too, and Windows' volume pop-up shows what's playing.
- If a station stops by itself (a dropped connection), it tries again on its own a few times.
Some stations don't work any more, or only work in their own country. If one won't play, try another: there's usually more than one copy of a popular station.
## Keys
- Space plays and stops.
- M turns the sound off and on.
- + and - change the volume.
- Ctrl+F goes to the Find box.
## What's on
Many stations send the name of the song they're playing: it shows under the station's name. For BBC stations the programme and the song come from the BBC's own Sounds service.
## Songs heard
Songs heard lists the songs you've heard, newest first, with the time and the station.
- Copy puts the picked song's name on the clipboard.
- Find on YouTube looks it up.
- Clear list empties the list.
## Sleep timer
Sleep picks when the radio should stop by itself: in 15 minutes up to 2 hours. The sound fades out over the last 20 seconds. Pick Off to cancel it.

=== Favourites
## Your favourites
- Click the star beside any station to keep it in Favourites (click again to take it off).
- In Favourites, Up and Down change the order, Rename gives a station a name you like better, and Remove takes it off.
## Adding your own
- Add your own... adds a station by its web address (a stream address, or a .pls, .m3u or .m3u8 link), for stations that aren't in the list. Type its address and a name, then press Add to favourites.
- Import... adds the stations in a .m3u, .m3u8 or .pls file.
- Export... saves your favourites as an .m3u8 file that other players (such as VLC) can open.
## Recently played
Recently played lists the last 50 stations you played. Clear list empties it.

=== More
## When the app opens
Tick "Play the last station when the app opens" and it starts the station you played last as soon as it opens.
## Look
The Look button switches between Light, Dark and the same as Windows, from the next start.
## What's sent over the internet
The station list comes from radio-browser.info. When you play a station from the list, the app tells radio-browser.info which station (that's how it knows which stations are popular); nothing about you is sent.
The stations' logos and streams come from the stations themselves, and BBC programme and song names from the BBC. Your favourites, the songs you've heard and the settings stay on this PC.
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
'@.Replace('STYLES', $script:Styles)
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


#region CORE
# ---------------------------------------------------------------------------
#  The parts in C#: stations and their lists, the station list's web requests,
#  logos, and reading what's on now from the stream (or the BBC).
# ---------------------------------------------------------------------------
if (-not ('IrCore.Station' -as [type])) {
    Add-Type -ReferencedAssemblies PresentationCore, PresentationFramework, WindowsBase, System.Xaml, System.Core, System.Web.Extensions -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace IrCore {

// One radio station: from the station list (radio-browser.info), or one you added yourself.
public class Station : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    void Changed(string n) { var h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }

    public string Id { get; set; }
    public string Name { get; set; }
    public string Url { get; set; }
    public string Homepage { get; set; }
    public string Favicon { get; set; }
    public string Country { get; set; }
    public string CountryCode { get; set; }
    public string Language { get; set; }
    public string Tags { get; set; }
    public string Codec { get; set; }
    public int Bitrate { get; set; }
    public int Votes { get; set; }
    public int Clicks { get; set; }
    public bool Hls { get; set; }
    public bool Own { get; set; }
    public string LastPlayed { get; set; }   // yyyy-MM-dd HH:mm (Recent list)

    bool fav;
    public bool Fav { get { return fav; } set { if (fav != value) { fav = value; Changed("Fav"); Changed("Star"); } } }
    public string Star { get { return fav ? "" : ""; } }

    bool playing;
    public bool Playing { get { return playing; } set { if (playing != value) { playing = value; Changed("Playing"); } } }

    ImageSource logo;
    public ImageSource Logo { get { return logo; } set { logo = value; Changed("Logo"); Changed("HasLogo"); } }
    public bool HasLogo { get { return logo != null; } }

    public string Initials {
        get {
            string n = Regex.Replace(Name ?? "", @"[^\p{L}\p{N} ]", " ").Trim();
            if (n.Length == 0) return "?";
            var w = n.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            if (w.Length > 1 && w[0].Equals("BBC", StringComparison.OrdinalIgnoreCase)) {
                // BBC Radio 2 -> R2, BBC Radio London -> RL, BBC 6 Music -> 6M, BBC World Service -> WS
                bool radio = w.Any(x => x.Equals("Radio", StringComparison.OrdinalIgnoreCase));
                var rest = w.Skip(1).Where(x => !x.Equals("Radio", StringComparison.OrdinalIgnoreCase)).ToArray();
                if (rest.Length == 0) return "BBC";
                if (radio) return ("R" + rest[0].Substring(0, 1)).ToUpperInvariant();
                return (rest[0].Substring(0, 1) + (rest.Length > 1 ? rest[1].Substring(0, 1) : "")).ToUpperInvariant();
            }
            if (w.Length == 1) return w[0].Substring(0, Math.Min(2, w[0].Length)).ToUpperInvariant();
            return (w[0].Substring(0, 1) + w[1].Substring(0, 1)).ToUpperInvariant();
        }
    }

    public string Info {
        get {
            var p = new List<string>();
            if (Own) p.Add("Your own station");
            if (!string.IsNullOrEmpty(Codec) && Codec != "UNKNOWN") p.Add(Codec);
            if (Bitrate > 0) p.Add(Bitrate + "k");
            if (!string.IsNullOrEmpty(Country)) p.Add(Country);
            string t = FirstTags(3);
            if (t.Length > 0) p.Add(t);
            if (!string.IsNullOrEmpty(LastPlayed)) p.Add("played " + When(LastPlayed));
            return string.Join("  ·  ", p);
        }
    }

    public string Tip {
        get {
            var sb = new StringBuilder(Name ?? "");
            if (!string.IsNullOrEmpty(Tags)) sb.Append("\n" + Tags.Replace(",", ", "));
            if (!string.IsNullOrEmpty(Language)) sb.Append("\nLanguage: " + Language);
            if (!string.IsNullOrEmpty(Homepage)) sb.Append("\n" + Homepage);
            return sb.ToString();
        }
    }

    public string FirstTags(int n) {
        if (string.IsNullOrEmpty(Tags)) return "";
        return string.Join(", ", Tags.Split(',').Select(x => x.Trim()).Where(x => x.Length > 0 && x.Length < 24).Take(n));
    }

    static string When(string s) {
        DateTime d;
        if (!DateTime.TryParseExact(s, "yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out d)) return s;
        if (d.Date == DateTime.Today) return "today " + d.ToString("HH:mm");
        if (d.Date == DateTime.Today.AddDays(-1)) return "yesterday " + d.ToString("HH:mm");
        return d.ToString("d MMM HH:mm", CultureInfo.InvariantCulture);
    }

    public void Refresh() { Changed("Info"); Changed("Name"); Changed("Initials"); Changed("Tip"); }

    public Station Copy() { return (Station)MemberwiseClone(); }

    public Dictionary<string, object> ToDict() {
        var d = new Dictionary<string, object>();
        d["Id"] = Id; d["Name"] = Name; d["Url"] = Url; d["Homepage"] = Homepage; d["Favicon"] = Favicon;
        d["Country"] = Country; d["CountryCode"] = CountryCode; d["Language"] = Language; d["Tags"] = Tags;
        d["Codec"] = Codec; d["Bitrate"] = Bitrate; d["Hls"] = Hls; d["Own"] = Own;
        if (!string.IsNullOrEmpty(LastPlayed)) d["LastPlayed"] = LastPlayed;
        return d;
    }

    static string S(Dictionary<string, object> d, string k) { object v; return d.TryGetValue(k, out v) && v != null ? Convert.ToString(v, CultureInfo.InvariantCulture) : ""; }
    static int I(Dictionary<string, object> d, string k) { int i; return int.TryParse(S(d, k), out i) ? i : 0; }
    static bool B(Dictionary<string, object> d, string k) { string s = S(d, k); return s == "1" || s.Equals("true", StringComparison.OrdinalIgnoreCase); }

    public static Station FromDict(Dictionary<string, object> d) {
        var s = new Station {
            Id = S(d, "Id"), Name = S(d, "Name").Trim(), Url = S(d, "Url"), Homepage = S(d, "Homepage"), Favicon = S(d, "Favicon"),
            Country = S(d, "Country"), CountryCode = S(d, "CountryCode"), Language = S(d, "Language"), Tags = S(d, "Tags"),
            Codec = S(d, "Codec"), Bitrate = I(d, "Bitrate"), Hls = B(d, "Hls"), Own = B(d, "Own"), LastPlayed = S(d, "LastPlayed")
        };
        return s;
    }

    // A station from radio-browser.info's JSON
    public static Station FromApi(Dictionary<string, object> d) {
        string url = S(d, "url_resolved");
        if (url.Length == 0) url = S(d, "url");
        var s = new Station {
            Id = S(d, "stationuuid"), Name = Regex.Replace(S(d, "name"), @"\s+", " ").Trim(), Url = url.Trim(), Homepage = S(d, "homepage").Trim(),
            Favicon = S(d, "favicon").Trim(), CountryCode = S(d, "countrycode").ToUpperInvariant(), Language = S(d, "language"),
            Tags = S(d, "tags"), Codec = S(d, "codec"), Bitrate = I(d, "bitrate"), Votes = I(d, "votes"), Clicks = I(d, "clickcount"),
            Hls = S(d, "hls") == "1" || url.IndexOf(".m3u8", StringComparison.OrdinalIgnoreCase) >= 0
        };
        s.Country = CountryName(s.CountryCode, S(d, "country"));
        if (s.Codec == "UNKNOWN" && s.Hls) s.Codec = "AAC";
        if (s.Bitrate == 0) { var bm = Regex.Match(url, @"audio(?:%3d|=)(\d{2,3})000", RegexOptions.IgnoreCase); if (bm.Success) s.Bitrate = int.Parse(bm.Groups[1].Value); }
        return s;
    }

    public static string CountryName(string code, string fallback) {
        if (!string.IsNullOrEmpty(code) && code.Length == 2) {
            try { return new RegionInfo(code).EnglishName; } catch { /* not a country code Windows knows: use the fallback */ }
        }
        string f = (fallback ?? "").Trim();
        if (f.StartsWith("The ", StringComparison.OrdinalIgnoreCase)) f = f.Substring(4);
        return f;
    }
}

public class Country {
    public string Code { get; set; }
    public string Name { get; set; }
    public int Count { get; set; }
    public string Label { get { return Code.Length == 0 ? Name : Name + "  (" + Count.ToString("N0", CultureInfo.InvariantCulture) + ")"; } }
    public override string ToString() { return Label; }
}

public class Heard {
    public string Time { get; set; }      // yyyy-MM-dd HH:mm
    public string Song { get; set; }
    public string Station { get; set; }
    public string When {
        get {
            DateTime d;
            if (!DateTime.TryParseExact(Time, "yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out d)) return Time;
            return d.Date == DateTime.Today ? d.ToString("HH:mm") : d.ToString("d MMM", CultureInfo.InvariantCulture);
        }
    }
}

// A web request that runs in the background; the window checks Done with a timer.
public class Job {
    public volatile bool Done;
    public string Text;
    public string Error;
    public object Result;
    public string Url;
}

public static class Net {
    public static string UserAgent = "Internet-Radio-Player";

    public static string Get(string url, int timeoutMs) {
        var req = (HttpWebRequest)WebRequest.Create(url);
        req.UserAgent = UserAgent;
        req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs;
        req.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
        req.Accept = "application/json, */*";
        using (var resp = (HttpWebResponse)req.GetResponse())
        using (var st = resp.GetResponseStream())
        using (var r = new StreamReader(st, Encoding.UTF8)) {
            return r.ReadToEnd();
        }
    }

    public static byte[] GetBytes(string url, int timeoutMs, int maxBytes) {
        var req = (HttpWebRequest)WebRequest.Create(url);
        req.UserAgent = UserAgent;
        req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs;
        req.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
        using (var resp = (HttpWebResponse)req.GetResponse())
        using (var st = resp.GetResponseStream())
        using (var ms = new MemoryStream()) {
            var buf = new byte[16384]; int n;
            while ((n = st.Read(buf, 0, buf.Length)) > 0) {
                ms.Write(buf, 0, n);
                if (ms.Length > maxBytes) throw new Exception("too big");
            }
            return ms.ToArray();
        }
    }

    public static Job Start(string url, int timeoutMs) {
        var j = new Job { Url = url };
        Task.Run(() => {
            try { j.Text = Get(url, timeoutMs); }
            catch (Exception e) { j.Error = e.Message; }
            j.Done = true;
        });
        return j;
    }

    // Fire and forget (the station list's click count, which it asks players to send)
    public static void Ping(string url) {
        Task.Run(() => { try { Get(url, 8000); } catch { /* only a click count: nothing to do if it fails */ } });
    }

    // The station list (radio-browser.info) runs on several servers: use whichever answers.
    public static string ApiOverride;          // a test server instead (INTERNET_RADIO_PLAYER_API)
    public static volatile string ApiBase;
    static readonly string[] Fallbacks = { "de1.api.radio-browser.info", "de2.api.radio-browser.info", "fi1.api.radio-browser.info" };

    static List<string> Candidates() {
        var list = new List<string>();
        if (!string.IsNullOrEmpty(ApiOverride)) { list.Add(ApiOverride.TrimEnd('/')); return list; }
        if (!string.IsNullOrEmpty(ApiBase)) list.Add(ApiBase);
        var names = new List<string>();
        try { names = Directory.Servers(Get("https://all.api.radio-browser.info/json/servers", 6000)); } catch { /* server list unreachable: use the known servers */ }
        var rnd = new Random();
        foreach (var n in names.OrderBy(x => rnd.Next())) { string b = "https://" + n; if (!list.Contains(b)) list.Add(b); }
        foreach (var n in Fallbacks) { string b = "https://" + n; if (!list.Contains(b)) list.Add(b); }
        return list;
    }

    public static Job Api(string pathAndQuery) {
        var j = new Job { Url = pathAndQuery };
        Task.Run(() => {
            var tried = new List<string>();
            Func<string, bool> attempt = b => {
                tried.Add(b);
                try { j.Text = Get(b + pathAndQuery, 20000); ApiBase = b; j.Error = null; return true; }
                catch (Exception e) { j.Error = e.Message; return false; }
            };
            bool ok = !string.IsNullOrEmpty(ApiBase) && string.IsNullOrEmpty(ApiOverride) && attempt(ApiBase);
            if (!ok) foreach (var b in Candidates()) { if (tried.Contains(b)) continue; if (attempt(b)) break; }
            j.Done = true;
        });
        return j;
    }

    public static void Clicked(string stationId) {
        if (string.IsNullOrEmpty(stationId) || stationId.StartsWith("own-")) return;
        Api("/json/url/" + Uri.EscapeDataString(stationId));
    }

    // Plays from .pls and .m3u (not HLS .m3u8) are playlists: the first stream in them is the station.
    public static string FirstStream(string text) {
        foreach (var raw in (text ?? "").Split('\n')) {
            string line = raw.Trim();
            int eq = line.IndexOf('=');
            if (line.StartsWith("File", StringComparison.OrdinalIgnoreCase) && eq > 0) line = line.Substring(eq + 1).Trim();
            if (line.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || line.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) return line;
        }
        return null;
    }
}

public static class Directory {
    static JavaScriptSerializer Js() { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }; }

    // Stations from the station list, best first, without repeats (same name or same address).
    public static List<Station> Parse(string json) {
        var list = new List<Station>();
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var urls = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var arr = Js().Deserialize<object[]>(json);
        if (arr == null) return list;
        foreach (var o in arr) {
            var d = o as Dictionary<string, object>;
            if (d == null) continue;
            var s = Station.FromApi(d);
            if (s.Name.Length == 0 || s.Url.Length == 0 || !s.Url.StartsWith("http", StringComparison.OrdinalIgnoreCase)) continue;
            if (!names.Add(s.Name) || !urls.Add(s.Url.TrimEnd('/'))) continue;
            list.Add(s);
        }
        return list;
    }

    public static List<Country> Countries(string json) {
        var map = new Dictionary<string, Country>(StringComparer.OrdinalIgnoreCase);
        var arr = Js().Deserialize<object[]>(json);
        if (arr != null) {
            foreach (var o in arr) {
                var d = o as Dictionary<string, object>;
                if (d == null) continue;
                object c, n, k;
                d.TryGetValue("iso_3166_1", out c); d.TryGetValue("name", out n); d.TryGetValue("stationcount", out k);
                string code = Convert.ToString(c ?? "").ToUpperInvariant();
                if (code.Length != 2) continue;
                string nm = Station.CountryName(code, Convert.ToString(n ?? ""));
                if (nm.Length == 0) continue;
                int count = 0; int.TryParse(Convert.ToString(k ?? "0"), out count);
                Country have;
                if (map.TryGetValue(code, out have)) { have.Count += count; continue; }
                map[code] = new Country { Code = code, Name = nm, Count = count };
            }
        }
        return map.Values.Where(x => x.Count > 0).OrderBy(x => x.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    public static List<string> Servers(string json) {
        var res = new List<string>();
        var arr = Js().Deserialize<object[]>(json);
        if (arr == null) return res;
        foreach (var o in arr) {
            var d = o as Dictionary<string, object>;
            object n;
            if (d != null && d.TryGetValue("name", out n) && n != null) {
                string s = n.ToString();
                if (!res.Contains(s)) res.Add(s);
            }
        }
        return res;
    }

    // Which stations show for a quick pick (BBC, Pop ...) and the words in the find box.
    static readonly Dictionary<string, string[]> Picks = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase) {
        { "Pop", new[] { "pop", "hits", "top 40", "chart" } },
        { "Rock", new[] { "rock", "metal", "indie", "alternative", "punk" } },
        { "Dance", new[] { "dance", "house", "electronic", "edm", "techno", "trance", "drum and bass", "garage" } },
        { "News and talk", new[] { "news", "talk", "sport", "speech", "comedy", "drama" } },
        { "Classical", new[] { "classical", "opera", "orchestra", "baroque" } },
        { "Jazz and soul", new[] { "jazz", "soul", "blues", "funk", "r&b", "rnb", "motown" } },
        { "Oldies", new[] { "oldies", "60s", "70s", "80s", "90s", "00s", "retro", "decades", "classic hits" } },
        { "Country and folk", new[] { "country", "folk", "americana", "celtic", "irish" } },
        { "Local", new[] { "local", "community", "regional" } }
    };

    public static bool PickMatches(Station s, string pick) {
        if (string.IsNullOrEmpty(pick) || pick == "All") return true;
        string name = (s.Name ?? "").ToLowerInvariant();
        if (pick == "BBC") return Regex.IsMatch(name, @"\bbbc\b");
        var dm = Regex.Match(pick, @"^(\d0)s$");
        if (dm.Success) {
            // 80s: "80s", "80's", "1980s" or "eighties" in the name or the tags
            string d = dm.Groups[1].Value;
            string word = d == "60" ? "sixties" : d == "70" ? "seventies" : d == "80" ? "eighties" : d == "90" ? "nineties" : "noughties";
            string full = d == "00" ? "2000" : "19" + d;
            string hay = name + " " + (s.Tags ?? "").ToLowerInvariant();
            return Regex.IsMatch(hay, @"(?<!\d)(" + d + "|" + full + @")'?s\b") || hay.Contains(word);
        }
        string[] words;
        if (!Picks.TryGetValue(pick, out words)) return true;
        string tags = "," + (s.Tags ?? "").ToLowerInvariant() + ",";
        foreach (var w in words) {
            if (tags.Contains("," + w + ",") || tags.Contains(" " + w) || tags.Contains(w + " ") || name.Contains(w)) return true;
        }
        return false;
    }

    public static bool WordsMatch(Station s, string[] words) {
        if (words == null || words.Length == 0) return true;
        string hay = ((s.Name ?? "") + " " + (s.Tags ?? "") + " " + (s.Country ?? "") + " " + (s.Language ?? "") + " " + (s.Codec ?? "")).ToLowerInvariant();
        foreach (var w in words) if (!hay.Contains(w)) return false;
        return true;
    }

    public static List<Station> Filter(IEnumerable<Station> list, string find, string pick) {
        var words = (find ?? "").ToLowerInvariant().Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
        return list.Where(s => PickMatches(s, pick) && WordsMatch(s, words)).ToList();
    }
}

// Favourites and Recent, kept as JSON in the data folder
public static class Store {
    static JavaScriptSerializer Js() { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }; }

    public static List<Station> Load(string path) {
        var list = new List<Station>();
        if (!File.Exists(path)) return list;
        var arr = Js().Deserialize<object[]>(File.ReadAllText(path, Encoding.UTF8));
        if (arr == null) return list;
        foreach (var o in arr) {
            var d = o as Dictionary<string, object>;
            if (d == null) continue;
            var s = Station.FromDict(d);
            if (s.Url.Length > 0 && s.Name.Length > 0) list.Add(s);
        }
        return list;
    }

    public static void Save(string path, IEnumerable<Station> list) {
        string tmp = path + ".tmp";
        File.WriteAllText(tmp, Js().Serialize(list.Select(s => s.ToDict()).ToArray()), new UTF8Encoding(false));
        if (File.Exists(path)) File.Replace(tmp, path, null); else File.Move(tmp, path);
    }

    public static List<Heard> LoadHeard(string path) {
        var list = new List<Heard>();
        if (!File.Exists(path)) return list;
        var arr = Js().Deserialize<Heard[]>(File.ReadAllText(path, Encoding.UTF8));
        if (arr != null) list.AddRange(arr.Where(h => h != null && !string.IsNullOrEmpty(h.Song)));
        return list;
    }

    public static void SaveHeard(string path, IEnumerable<Heard> list) {
        File.WriteAllText(path, Js().Serialize(list.ToArray()), new UTF8Encoding(false));
    }

    public static List<Station> ParseCache(string json) {
        var list = new List<Station>();
        var arr = Js().Deserialize<object[]>(json);
        if (arr == null) return list;
        foreach (var o in arr) { var d = o as Dictionary<string, object>; if (d != null) list.Add(Station.FromDict(d)); }
        return list;
    }

    public static string ToJson(IEnumerable<Station> list) { return Js().Serialize(list.Select(s => s.ToDict()).ToArray()); }

    // Stations from an .m3u / .m3u8 / .pls file of stations
    public static List<Station> ReadPlaylist(string text) {
        var list = new List<Station>();
        if (text == null) return list;
        if (text.Contains("#EXT-X-")) return list;   // that's a stream (HLS), not a list of stations
        var lines = text.Replace("\r", "").Split('\n').Select(x => x.Trim()).ToArray();
        bool pls = lines.Any(l => l.Equals("[playlist]", StringComparison.OrdinalIgnoreCase));
        if (pls) {
            var files = new SortedDictionary<int, string>(); var titles = new Dictionary<int, string>();
            foreach (var l in lines) {
                var m = Regex.Match(l, @"^(File|Title)(\d+)=(.*)$", RegexOptions.IgnoreCase);
                if (!m.Success) continue;
                int n = int.Parse(m.Groups[2].Value);
                if (m.Groups[1].Value.Equals("File", StringComparison.OrdinalIgnoreCase)) files[n] = m.Groups[3].Value.Trim(); else titles[n] = m.Groups[3].Value.Trim();
            }
            foreach (var kv in files) {
                if (!kv.Value.StartsWith("http", StringComparison.OrdinalIgnoreCase)) continue;
                string t; titles.TryGetValue(kv.Key, out t);
                list.Add(NewOwn(string.IsNullOrEmpty(t) ? NameFromUrl(kv.Value) : t, kv.Value));
            }
            return list;
        }
        string name = null, logo = null;
        foreach (var l in lines) {
            if (l.StartsWith("#EXTINF", StringComparison.OrdinalIgnoreCase)) {
                int c = l.LastIndexOf(',');
                name = c >= 0 ? l.Substring(c + 1).Trim() : null;
                var lm = Regex.Match(l, "tvg-logo=\"([^\"]+)\"");
                logo = lm.Success ? lm.Groups[1].Value : null;
                continue;
            }
            if (l.StartsWith("#") || l.Length == 0) continue;
            if (!l.StartsWith("http", StringComparison.OrdinalIgnoreCase)) { name = null; logo = null; continue; }
            var s = NewOwn(string.IsNullOrEmpty(name) ? NameFromUrl(l) : name, l);
            if (!string.IsNullOrEmpty(logo)) s.Favicon = logo;
            list.Add(s);
            name = null; logo = null;
        }
        return list;
    }

    public static string WritePlaylist(IEnumerable<Station> list) {
        var sb = new StringBuilder("#EXTM3U\r\n");
        foreach (var s in list) {
            sb.Append("#EXTINF:-1");
            if (!string.IsNullOrEmpty(s.Favicon)) sb.Append(" tvg-logo=\"" + s.Favicon.Replace("\"", "") + "\"");
            sb.Append("," + (s.Name ?? "").Replace("\r", " ").Replace("\n", " ") + "\r\n" + s.Url + "\r\n");
        }
        return sb.ToString();
    }

    public static Station NewOwn(string name, string url) {
        return new Station { Id = "own-" + Guid.NewGuid().ToString("N").Substring(0, 12), Name = name.Trim(), Url = url.Trim(), Own = true,
                             Hls = url.IndexOf(".m3u8", StringComparison.OrdinalIgnoreCase) >= 0 };
    }

    public static string NameFromUrl(string url) {
        try { var u = new Uri(url); return u.Host.StartsWith("www.") ? u.Host.Substring(4) : u.Host; } catch { return url; }
    }
}

// Station logos: fetched in the background, kept in the Logos folder, shown when ready.
public static class Logos {
    public static string Folder;
    static readonly Queue<Station> queue = new Queue<Station>();
    static readonly Dictionary<string, ImageSource> made = new Dictionary<string, ImageSource>();
    static readonly HashSet<string> queued = new HashSet<string>();
    static int workers;

    public static string Hash(string s) {
        using (var sha = SHA1.Create()) {
            return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(s ?? ""))).Replace("-", "").Substring(0, 20).ToLowerInvariant();
        }
    }

    public static string CachePath(string url) { return Path.Combine(Folder, Hash(url) + ".img"); }

    public static void Want(Station s) {
        if (s == null || s.Logo != null || string.IsNullOrEmpty(s.Favicon) || !s.Favicon.StartsWith("http", StringComparison.OrdinalIgnoreCase)) return;
        lock (queue) {
            ImageSource img;
            if (made.TryGetValue(s.Favicon, out img)) { if (img != null) s.Logo = img; return; }
            queue.Enqueue(s);
            if (workers < 4) { workers++; var t = new Thread(Work) { IsBackground = true, Priority = ThreadPriority.BelowNormal }; t.Start(); }
        }
    }

    static void Work() {
        while (true) {
            Station s;
            lock (queue) {
                if (queue.Count == 0) { workers--; return; }
                s = queue.Dequeue();
            }
            try { s.Logo = Get(s.Favicon); } catch { /* no logo for this station */ }
        }
    }

    public static ImageSource Get(string url) {
        lock (queue) { ImageSource have; if (made.TryGetValue(url, out have)) return have; }
        ImageSource img = null;
        string path = CachePath(url), miss = Path.Combine(Folder, Hash(url) + ".none");
        try {
            byte[] bytes = null;
            if (File.Exists(path)) bytes = File.ReadAllBytes(path);
            else if (!File.Exists(miss) || File.GetLastWriteTime(miss) < DateTime.Now.AddDays(-7)) {
                try { bytes = Net.GetBytes(url, 8000, 600000); File.WriteAllBytes(path, bytes); if (File.Exists(miss)) File.Delete(miss); }
                catch { File.WriteAllText(miss, ""); }
            }
            if (bytes != null) img = Decode(bytes, 96);
        } catch { img = null; }
        lock (queue) { made[url] = img; }
        return img;
    }

    public static ImageSource Decode(byte[] bytes, int px) {
        try {
            var dec = BitmapDecoder.Create(new MemoryStream(bytes), BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
            BitmapSource best = dec.Frames.OrderByDescending(f => f.PixelWidth).First();
            if (best.PixelWidth < 8) return null;
            if (best.PixelWidth > px * 2) {
                double k = (double)px * 2 / best.PixelWidth;
                best = new TransformedBitmap(best, new ScaleTransform(k, k));
            }
            var frozen = new WriteableBitmap(best);
            frozen.Freeze();
            return frozen;
        } catch { return null; }
    }
}

// What's on now: the song name stations send in their stream (ICY), or for BBC stations
// the programme and song from the BBC's own Sounds data.
public class Watcher {
    public volatile string Song = "";
    public volatile string Show = "";
    public volatile string StreamName = "";
    public volatile int Version;
    public volatile bool Stop;
    public string Url, Bbc, BbcBase;

    public static string BbcService(string url) {
        if (string.IsNullOrEmpty(url)) return null;
        string u = url.ToLowerInvariant();
        if (u.IndexOf("bbc", StringComparison.Ordinal) < 0) return null;
        var m = Regex.Match(u, @"/(bbc_[a-z0-9_]+?)(?:\.isml|\.m3u8|/|\?|$)");
        return m.Success ? m.Groups[1].Value : null;
    }

    public void Begin() { var t = new Thread(Run) { IsBackground = true, Priority = ThreadPriority.BelowNormal }; t.Start(); }

    void Set(string song, string show, string name) {
        bool ch = false;
        if (song != null && song != Song) { Song = song; ch = true; }
        if (show != null && show != Show) { Show = show; ch = true; }
        if (name != null && Regex.IsMatch(name, @"^(no ?name|unspecified.*|stream|radio|-|n/a|untitled)$", RegexOptions.IgnoreCase)) name = "";
        if (name != null && name != StreamName) { StreamName = name; ch = true; }
        if (ch) Version++;
    }

    void Run() {
        int fails = 0;
        bool hls = Url.IndexOf(".m3u8", StringComparison.OrdinalIgnoreCase) >= 0;
        while (!Stop) {
            int wait = 20;
            try {
                if (!string.IsNullOrEmpty(Bbc)) { ReadBbc(); wait = 30; }
                else if (!hls) {
                    string name;
                    string title = ReadIcy(Url, 0, out name);
                    if (title == null && fails++ >= 1) return;   // the stream doesn't send song names
                    Set(title ?? "", null, name);
                } else return;
            } catch {
                if (++fails > 6) return;
            }
            for (int i = 0; i < wait * 10 && !Stop; i++) Thread.Sleep(100);
        }
    }

    static JavaScriptSerializer Js() { return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }; }

    static object Walk(object o, params string[] path) {
        foreach (var p in path) {
            int idx;
            if (int.TryParse(p, out idx)) { var a = o as object[]; if (a == null) { var al = o as System.Collections.ArrayList; if (al == null || al.Count <= idx) return null; o = al[idx]; continue; } if (a.Length <= idx) return null; o = a[idx]; }
            else { var d = o as Dictionary<string, object>; object v; if (d == null || !d.TryGetValue(p, out v)) return null; o = v; }
        }
        return o;
    }
    static string Str(object o) { return o == null ? "" : Convert.ToString(o, CultureInfo.InvariantCulture).Trim(); }

    void ReadBbc() {
        string show = "", song = "";
        try {
            var b = Js().DeserializeObject(Net.Get(BbcBase + "/v2/broadcasts/latest?service=" + Bbc + "&on_air=now", 10000));
            var prog = Walk(b, "data", "0", "programme", "titles");
            string a = Str(Walk(prog, "primary")), c = Str(Walk(prog, "secondary"));
            show = a.Length > 0 && c.Length > 0 && !c.Equals(a, StringComparison.OrdinalIgnoreCase) ? a + ": " + c : (a.Length > 0 ? a : c);
        } catch { /* no programme details: show none */ }
        try {
            var s = Js().DeserializeObject(Net.Get(BbcBase + "/v2/services/" + Bbc + "/segments/latest?experience=domestic&offset=0&limit=1", 10000));
            var item = Walk(s, "data", "0");
            object np = Walk(item, "offset", "now_playing");
            if (np is bool && (bool)np) {
                string artist = Str(Walk(item, "titles", "primary")), title = Str(Walk(item, "titles", "secondary"));
                song = artist.Length > 0 && title.Length > 0 ? artist + " - " + title : artist + title;
            }
        } catch { /* no song details: show none */ }
        Set(song, show, null);
    }

    // Reads one song name from an Icecast/SHOUTcast stream, then hangs up.
    public static string ReadIcy(string url, int depth, out string name) {
        name = null;
        var u = new Uri(url);
        using (var tcp = new TcpClient()) {
            var ar = tcp.BeginConnect(u.Host, u.Port, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(7000)) throw new TimeoutException();
            tcp.EndConnect(ar);
            tcp.ReceiveTimeout = 9000; tcp.SendTimeout = 9000;
            Stream st = tcp.GetStream();
            if (u.Scheme == "https") {
                var ssl = new SslStream(st, false);
                ssl.AuthenticateAsClient(u.Host, null, SslProtocols.Tls12, false);
                st = ssl;
            }
            string host = u.IsDefaultPort ? u.Host : u.Host + ":" + u.Port;
            string req = "GET " + u.PathAndQuery + " HTTP/1.0\r\nHost: " + host + "\r\nUser-Agent: " + Net.UserAgent + "\r\nIcy-MetaData: 1\r\nAccept: */*\r\nConnection: close\r\n\r\n";
            var rb = Encoding.ASCII.GetBytes(req);
            st.Write(rb, 0, rb.Length);
            // headers
            var head = new StringBuilder();
            int b, crlf = 0;
            while (crlf < 4 && head.Length < 16384) {
                b = st.ReadByte();
                if (b < 0) break;
                head.Append((char)b);
                if (b == '\r' || b == '\n') crlf++; else crlf = 0;
            }
            var lines = head.ToString().Split(new[] { "\r\n", "\n" }, StringSplitOptions.None);
            var parts = lines[0].Split(' ');
            int code = parts.Length > 1 ? int.Parse(parts[1]) : 0;
            var hdr = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var l in lines.Skip(1)) { int c = l.IndexOf(':'); if (c > 0) hdr[l.Substring(0, c).Trim()] = l.Substring(c + 1).Trim(); }
            if (code >= 300 && code < 400 && depth < 4 && hdr.ContainsKey("Location")) return ReadIcy(new Uri(u, hdr["Location"]).ToString(), depth + 1, out name);
            if (code != 200) return null;
            string n; if (hdr.TryGetValue("icy-name", out n) && n.Length > 0) name = Fix(Encoding.GetEncoding(28591).GetBytes(n));
            string mi; int metaint;
            if (!hdr.TryGetValue("icy-metaint", out mi) || !int.TryParse(mi, out metaint) || metaint <= 0 || metaint > 512000) return null;
            var buf = new byte[8192];
            int left = metaint;
            while (left > 0) { int got = st.Read(buf, 0, Math.Min(buf.Length, left)); if (got <= 0) return null; left -= got; }
            int len = st.ReadByte();
            if (len <= 0) return "";
            var meta = new byte[len * 16]; int have = 0;
            while (have < meta.Length) { int got = st.Read(meta, have, meta.Length - have); if (got <= 0) break; have += got; }
            string text = Fix(meta.Take(have).ToArray());
            var m = Regex.Match(text, @"StreamTitle='(.*?)';", RegexOptions.Singleline);
            if (!m.Success) return "";
            return Tidy(m.Groups[1].Value);
        }
    }

    // UTF-8 if it is UTF-8, else Windows Latin.
    static string Fix(byte[] bytes) {
        int end = Array.IndexOf(bytes, (byte)0); if (end < 0) end = bytes.Length;
        var utf = new UTF8Encoding(false, true);
        try { return utf.GetString(bytes, 0, end); } catch { return Encoding.GetEncoding(1252).GetString(bytes, 0, end); }
    }

    public static string Tidy(string t) {
        t = Regex.Replace(t ?? "", @"\s+", " ").Trim();
        if (Regex.IsMatch(t, @"^[\s\-–|.]*$")) return "";
        return t;
    }
}
}

'@
}
#endregion CORE

[IrCore.Net]::UserAgent = "Internet-Radio-Player/$script:AppVersion"
[IrCore.Net]::ApiOverride = $script:ApiOverride
[IrCore.Logos]::Folder = $script:LogoDir

#region PLAYER
# ---------------------------------------------------------------------------
#  Playing: Windows' own media player (Windows.Media.Playback), which plays
#  MP3, AAC and HLS streams (the BBC's) with nothing else installed. Its state
#  is read by a timer, so nothing runs on its own threads.
# ---------------------------------------------------------------------------
$null = [Windows.Media.Playback.MediaPlayer, Windows.Media.Playback, ContentType = WindowsRuntime]
$null = [Windows.Media.Core.MediaSource, Windows.Media.Core, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.RandomAccessStreamReference, Windows.Storage.Streams, ContentType = WindowsRuntime]
$script:Player = New-Object Windows.Media.Playback.MediaPlayer
try { $script:Player.AudioCategory = [Windows.Media.Playback.MediaPlayerAudioCategory]::Media } catch { Write-Verbose 'no audio category' }

$script:Current = $null     # the station playing (or played last)
$script:Source = $null      # its MediaSource (says when a stream has failed)
$script:Want = $false       # the radio should be playing
$script:Play = $null        # how the current play is going: Started, Seen, LastPos, LastMove, Tries
$script:Watch = $null       # IrCore.Watcher: what's on now
$script:WatchVersion = -1
$script:SleepAt = $null
$script:SleepVolume = $null
$script:LastSong = ''

function Resolve-StreamUrl([string]$Url) {
    <# .pls and .m3u links (not HLS .m3u8) are playlists: play the first stream in them. #>
    if ($Url -notmatch '\.(pls|m3u)(\?|$)') { return $Url }
    try {
        $first = [IrCore.Net]::FirstStream([IrCore.Net]::Get($Url, 10000))
        if ($first) { return $first }
    } catch { Write-AppLog "Playlist $Url couldn't be read: $($_.Exception.Message)" }
    return $Url
}

function Start-Station {
    param([IrCore.Station]$Station, [switch]$Retry)
    if (-not $Station) { Set-Status 'Pick a station first.' 'Warn'; return }
    $tries = if ($Retry -and $script:Play) { $script:Play.Tries + 1 } else { 0 }
    Stop-Station -Quiet -KeepWant
    $script:Current = $Station
    Set-PlayingMark $Station.Id
    $script:Want = $true
    $url = Resolve-StreamUrl $Station.Url
    try {
        $script:Source = [Windows.Media.Core.MediaSource]::CreateFromUri([Uri]$url)
        $script:Player.Source = $script:Source
        $script:Player.Play()
    } catch {
        $script:Want = $false
        Set-PlayingMark ''
        Show-NowPlaying
        Set-Status "$($Station.Name) couldn't be started: $($_.Exception.Message)" 'Bad'
        return
    }
    $now = Get-Date
    $script:Play = @{ Started = $now; Seen = $false; LastPos = [TimeSpan]::Zero; LastMove = $now; Tries = $tries }
    # What's on now
    $w = New-Object IrCore.Watcher
    $w.Url = $url
    $w.Bbc = [IrCore.Watcher]::BbcService($url)
    $w.BbcBase = $script:BbcBase
    $w.Begin()
    $script:Watch = $w; $script:WatchVersion = -1; $script:LastSong = ''
    if (-not $Retry) {
        Add-Recent $Station
        [IrCore.Net]::Clicked($Station.Id)
        $script:Settings.LastStation = $Station.Id
        Write-AppLog "Playing $($Station.Name): $url"
    }
    Update-MediaKeys
    Show-NowPlaying
    if (-not $Retry) { Set-Status "Tuning in to $($Station.Name)..." }
}

function Stop-Station {
    param([switch]$Quiet, [switch]$KeepWant)
    if (-not $KeepWant) { $script:Want = $false }
    if ($script:Watch) { $script:Watch.Stop = $true; $script:Watch = $null }
    try { $script:Player.Pause(); $script:Player.Source = $null } catch { Write-Verbose 'already stopped' }
    if (-not $KeepWant) {
        Set-PlayingMark ''
        if (-not $Quiet) { Show-NowPlaying; Set-Status 'Stopped.' }
    }
}

function Switch-Play {
    <# The Play/Stop button and Space: stop what's playing, or play the picked (or last) station. #>
    if ($script:Want) { Stop-Station; return }
    $pick = $script:UI.LstStations.SelectedItem
    if ($pick) { Start-Station $pick } elseif ($script:Current) { Start-Station $script:Current } else { Set-Status 'Pick a station first, then press Play (or double-click it).' 'Warn' }
}

function Update-MediaKeys {
    <# Windows' media controls (the media keys and the volume pop-up) show the station and song. #>
    try {
        $smtc = $script:Player.SystemMediaTransportControls
        $du = $smtc.DisplayUpdater
        $du.Type = [Windows.Media.MediaPlaybackType]::Music
        $st = $script:Current
        if ($st) {
            $du.MusicProperties.Title = if ($script:LastSong) { $script:LastSong } else { $st.Name }
            $du.MusicProperties.Artist = if ($script:LastSong) { $st.Name } elseif ($script:Watch -and $script:Watch.Show) { $script:Watch.Show } else { 'Internet Radio Player' }
            $du.Thumbnail = if ($st.Favicon -match '^https?://') { [Windows.Storage.Streams.RandomAccessStreamReference]::CreateFromUri([Uri]$st.Favicon) } else { $null }
        }
        $du.Update()
    } catch { Write-Verbose "media keys: $($_.Exception.Message)" }
}

function Update-Player {
    <# Every quarter second: how the stream is going, what's on, the sleep timer. #>
    $st = $script:Current
    $state = [string]$script:Player.PlaybackSession.PlaybackState
    $ui = $script:UI
    if ($script:Want -and $script:Play) {
        $p = $script:Play
        $age = ((Get-Date) - $p.Started).TotalSeconds
        switch ($state) {
            'Playing' {
                $pos = $script:Player.PlaybackSession.Position
                if (-not $p.Seen) { $p.Seen = $true; $p.LastMove = Get-Date; Set-Status "Playing $($st.Name)." 'Good' }
                if ($pos -ne $p.LastPos) { $p.LastPos = $pos; $p.LastMove = Get-Date }
                elseif (((Get-Date) - $p.LastMove).TotalSeconds -gt 15) { Restart-Lost 'The station went quiet' ; return }
            }
            'None' {
                if ($age -gt 2 -or "$($script:Source.State)" -eq 'Failed') {
                    if ($p.Seen) { Restart-Lost 'The station stopped'; return }
                    Stop-Station -Quiet
                    Show-NowPlaying
                    Set-Status "$($st.Name) won't play just now. It may be off the air, or only for listeners in its own country: try another station." 'Bad'
                    Write-AppLog "Couldn't play $($st.Name): $($st.Url)"
                    return
                }
            }
            { $_ -in 'Opening', 'Buffering' } {
                if (-not $p.Seen -and ($age -gt 20 -or "$($script:Source.State)" -eq 'Failed')) {
                    Stop-Station -Quiet
                    Show-NowPlaying
                    Set-Status "$($st.Name) didn't answer. It may be off the air: try again later, or try another station." 'Bad'
                    Write-AppLog "No answer from $($st.Name): $($st.Url)"
                    return
                }
            }
        }
    }
    # What's on now
    $w = $script:Watch
    if ($w -and $w.Version -ne $script:WatchVersion) {
        $script:WatchVersion = $w.Version
        $song = [IrCore.Watcher]::Tidy($w.Song)
        if ($st -and ($song -eq $st.Name -or $song -eq $w.StreamName)) { $song = '' }
        if ($song -and $song -ne $script:LastSong) { Add-Heard $song $st.Name }
        $script:LastSong = $song
        Update-MediaKeys
    }
    Show-Lamp $state
    Update-Sleep
}

function Restart-Lost([string]$Why) {
    $st = $script:Current
    if ($script:Play.Tries -ge 3) {
        Stop-Station -Quiet
        Show-NowPlaying
        Set-Status "$Why and didn't come back after 3 tries. Press Play to try again." 'Bad'
        return
    }
    Write-AppLog "$Why ($($st.Name)); trying again"
    Set-Status "$Why. Trying again..." 'Warn'
    Start-Station $st -Retry
}

function Update-Sleep {
    if (-not $script:SleepAt) { return }
    $left = ($script:SleepAt - (Get-Date)).TotalSeconds
    $ui = $script:UI
    if ($left -le 0) {
        $script:SleepAt = $null
        if ($script:Want) { Stop-Station -Quiet; Show-NowPlaying }
        $script:Player.Volume = $ui.SldVolume.Value / 100
        $script:SleepVolume = $null
        $script:SleepSetting = $true; $ui.CmbSleep.SelectedIndex = 0; $script:SleepSetting = $false
        $ui.TxtSleep.Text = ''
        Set-Status "Sleep timer: the radio stopped at $((Get-Date).ToString('HH:mm'))."
        return
    }
    if ($left -lt 20 -and $script:Want) { $script:Player.Volume = ($ui.SldVolume.Value / 100) * ($left / 20) }
    $ui.TxtSleep.Text = "Stops at $($script:SleepAt.ToString('HH:mm'))"
}

function Set-Sleep {
    $ui = $script:UI
    $mins = @(0, 15, 30, 45, 60, 90, 120)[$ui.CmbSleep.SelectedIndex]
    $script:Player.Volume = $ui.SldVolume.Value / 100
    if ($mins -eq 0) { $script:SleepAt = $null; $ui.TxtSleep.Text = ''; Set-Status 'Sleep timer off.'; return }
    $script:SleepAt = (Get-Date).AddMinutes($mins)
    $ui.TxtSleep.Text = "Stops at $($script:SleepAt.ToString('HH:mm'))"
    Set-Status "Sleep timer: the radio stops at $($script:SleepAt.ToString('HH:mm'))."
}

function Set-Mute([bool]$Muted) {
    $script:Player.IsMuted = $Muted
    $script:Settings.Muted = [string]$Muted
    $script:UI.BtnMute.Content = if ($Muted) { [string][char]0xE74F } else { [string][char]0xE767 }
    $script:UI.BtnMute.ToolTip = if ($Muted) { 'Sound off: click to turn it on (M)' } else { 'Turn the sound off (M)' }
}
#endregion PLAYER

#region LISTS
# ---------------------------------------------------------------------------
#  The station lists: Favourites, UK stations, Search the world, Recently played
# ---------------------------------------------------------------------------
$script:Favs    = New-Object 'System.Collections.Generic.List[IrCore.Station]'
$script:Recent  = New-Object 'System.Collections.Generic.List[IrCore.Station]'
$script:UK      = New-Object 'System.Collections.Generic.List[IrCore.Station]'
$script:Found   = New-Object 'System.Collections.Generic.List[IrCore.Station]'
$script:Shown   = New-Object 'System.Collections.ObjectModel.ObservableCollection[IrCore.Station]'
$script:Heard   = New-Object 'System.Collections.ObjectModel.ObservableCollection[IrCore.Heard]'
$script:Countries = $null
$script:Tab = 'UK'
$script:UKJob = $null; $script:FindJob = $null; $script:CountryJob = $null
$script:UKNote = ''; $script:FoundNote = 'Type a name or a kind of music, or pick a country, then press Search.'
$script:Picks = @('All', 'BBC', 'Pop', 'Rock', 'Dance', 'News and talk', 'Classical', 'Jazz and soul', 'Oldies', '60s', '70s', '80s', '90s', '00s', 'Country and folk', 'Local')

function Read-Lists {
    try { foreach ($s in [IrCore.Store]::Load($script:FavPath)) { $s.Fav = $true; $script:Favs.Add($s) } }
    catch { Write-AppLog "favourites.json couldn't be read: $($_.Exception.Message)"; Copy-Item -LiteralPath $script:FavPath -Destination "$script:FavPath.bad" -Force -ErrorAction SilentlyContinue }
    try { foreach ($s in [IrCore.Store]::Load($script:RecentPath)) { $script:Recent.Add($s) } } catch { Write-AppLog "recent.json couldn't be read: $($_.Exception.Message)" }
    try { foreach ($h in [IrCore.Store]::LoadHeard($script:HeardPath)) { $script:Heard.Add($h) } } catch { Write-AppLog "songs-heard.json couldn't be read: $($_.Exception.Message)" }
    Update-FavMarks
}

function Save-Favs { try { [IrCore.Store]::Save($script:FavPath, $script:Favs) } catch { Write-AppLog "favourites.json couldn't be saved: $($_.Exception.Message)"; Set-Status "Your favourites couldn't be saved: $($_.Exception.Message)" 'Bad' } }
function Save-Recent { try { [IrCore.Store]::Save($script:RecentPath, $script:Recent) } catch { Write-AppLog "recent.json couldn't be saved: $($_.Exception.Message)" } }
function Save-Heard { try { [IrCore.Store]::SaveHeard($script:HeardPath, $script:Heard) } catch { Write-AppLog "songs-heard.json couldn't be saved: $($_.Exception.Message)" } }

function Get-FavIds {
    $ids = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($f in $script:Favs) { [void]$ids.Add($f.Id); [void]$ids.Add('url:' + $f.Url.TrimEnd('/')) }
    return , $ids
}

function Update-FavMarks {
    <# The star on every list shows whether the station is a favourite (by its Id, or the same address). #>
    $ids = Get-FavIds
    foreach ($list in @($script:UK, $script:Found, $script:Recent)) {
        foreach ($s in $list) { $s.Fav = $ids.Contains($s.Id) -or $ids.Contains('url:' + $s.Url.TrimEnd('/')) }
    }
    if ($script:Current) { $script:Current.Fav = $ids.Contains($script:Current.Id) -or $ids.Contains('url:' + $script:Current.Url.TrimEnd('/')) }
}

function Set-PlayingMark([string]$Id) {
    foreach ($list in @($script:Favs, $script:UK, $script:Found, $script:Recent)) { foreach ($s in $list) { $s.Playing = ($Id -and $s.Id -eq $Id) } }
    if ($script:Current) { $script:Current.Playing = [bool]$Id }
}

function Switch-Favourite([IrCore.Station]$Station) {
    if (-not $Station) { Set-Status 'Pick a station first.' 'Warn'; return }
    $have = @($script:Favs | Where-Object { $_.Id -eq $Station.Id -or $_.Url.TrimEnd('/') -eq $Station.Url.TrimEnd('/') })
    if ($have.Count) {
        foreach ($h in $have) { [void]$script:Favs.Remove($h) }
        Set-Status "Took $($Station.Name) out of your favourites."
    } else {
        $c = $Station.Copy(); $c.Fav = $true; $c.LastPlayed = ''; $c.Playing = $Station.Playing
        $script:Favs.Add($c)
        Set-Status "Added $($Station.Name) to your favourites." 'Good'
    }
    Save-Favs
    $Station.Fav = -not $have.Count
    Update-FavMarks
    Update-Tabs
    if ($script:Tab -eq 'Fav') { Show-Stations }
    Show-NowPlaying
}

function Add-Recent([IrCore.Station]$Station) {
    foreach ($r in @($script:Recent | Where-Object { $_.Id -eq $Station.Id })) { [void]$script:Recent.Remove($r) }
    $c = $Station.Copy(); $c.LastPlayed = (Get-Date).ToString('yyyy-MM-dd HH:mm'); $c.Playing = $true
    $script:Recent.Insert(0, $c)
    while ($script:Recent.Count -gt 50) { $script:Recent.RemoveAt(50) }
    Save-Recent
    Update-Tabs
    if ($script:Tab -eq 'Recent') { Show-Stations }
}

function Add-Heard([string]$Song, [string]$StationName) {
    # The same song on the same station within half an hour is the same play (the station was started again)
    $since = (Get-Date).AddMinutes(-30).ToString('yyyy-MM-dd HH:mm')
    if (@($script:Heard | Select-Object -First 20 | Where-Object { $_.Song -eq $Song -and $_.Station -eq $StationName -and $_.Time -ge $since }).Count) { return }
    $h = New-Object IrCore.Heard
    $h.Time = (Get-Date).ToString('yyyy-MM-dd HH:mm'); $h.Song = $Song; $h.Station = $StationName
    $script:Heard.Insert(0, $h)
    while ($script:Heard.Count -gt 300) { $script:Heard.RemoveAt(300) }
    Save-Heard
    Show-HeardState
}

function Get-TabList {
    switch ($script:Tab) { 'Fav' { return , $script:Favs } 'Recent' { return , $script:Recent } 'Find' { return , $script:Found } default { return , $script:UK } }
}

function Show-Stations {
    <# Fills the station list from the tab's list, the quick pick (UK) and the find box. #>
    $ui = $script:UI
    if (-not $ui) { return }
    $pick = if ($script:Tab -eq 'UK') { $script:Settings.Pick } else { 'All' }
    $keep = $ui.LstStations.SelectedItem
    $list = [IrCore.Directory]::Filter((Get-TabList), $ui.TxtFind.Text, $pick)
    $script:Shown = New-Object 'System.Collections.ObjectModel.ObservableCollection[IrCore.Station]' (, $list)
    $ui.LstStations.ItemsSource = $script:Shown
    Request-Logos 0 30
    if ($keep -and $script:Shown.Contains($keep)) { $ui.LstStations.SelectedItem = $keep }
    $all = (Get-TabList).Count
    $note = ''
    if ($script:Shown.Count -eq 0) {
        $note = switch ($script:Tab) {
            'Fav' { if ($all) { 'No favourites match.' } else { "No favourites yet.`n`nClick the star beside a station to keep it here. Add your own... adds a station that isn't in the list." } }
            'Recent' { if ($all) { 'No recent stations match.' } else { 'Stations you play show here.' } }
            'Find' { if ($script:FindJob) { 'Searching...' } elseif ($all) { 'None of these match the find box.' } else { $script:FoundNote } }
            default { if ($script:UKJob) { 'Getting the UK stations...' } elseif ($all) { 'No stations match. Try All, or clear the find box.' } else { $script:UKNote } }
        }
    }
    $ui.TxtNoStations.Text = $note
    $ui.TxtNoStations.Visibility = if ($note) { 'Visible' } else { 'Collapsed' }
    $ui.TxtCount.Text = if ($script:Shown.Count -ne $all) { '{0:N0} of {1:N0}' -f $script:Shown.Count, $all } elseif ($all) { '{0:N0} station{1}' -f $all, $(if ($all -eq 1) { '' } else { 's' }) } else { '' }
    Show-ListButtons
}

function Request-Logos([int]$From, [int]$Count) {
    <# Logos are fetched for the stations on screen (and a few more), not the whole list at once. #>
    $n = $script:Shown.Count
    for ($i = [Math]::Max(0, $From); $i -lt [Math]::Min($n, $From + $Count); $i++) { [IrCore.Logos]::Want($script:Shown[$i]) }
}

function Show-ListButtons {
    $ui = $script:UI
    $fav = $script:Tab -eq 'Fav'
    $ui.FavTools.Visibility = if ($fav) { 'Visible' } else { 'Collapsed' }
    $ui.BtnClearRecent.Visibility = if ($script:Tab -eq 'Recent') { 'Visible' } else { 'Collapsed' }
    $ui.UKTools.Visibility = if ($script:Tab -eq 'UK') { 'Visible' } else { 'Collapsed' }
    $ui.TxtUKNote.Visibility = $ui.UKTools.Visibility
    $ui.FindTools.Visibility = if ($script:Tab -eq 'Find') { 'Visible' } else { 'Collapsed' }
    $sel = $ui.LstStations.SelectedItem
    $ui.BtnWebsite.IsEnabled = $sel -and $sel.Homepage -match '^https?://'
    foreach ($b in 'BtnUp', 'BtnDown', 'BtnRename', 'BtnRemove') { $ui[$b].IsEnabled = [bool]$sel }
}

function Show-Summary {
    $f = $script:Favs.Count; $h = $script:Heard.Count
    $script:UI.TxtSummary.Text = '{0:N0} favourite{1}  ·  {2:N0} song{3} heard' -f $f, $(if ($f -eq 1) { '' } else { 's' }), $h, $(if ($h -eq 1) { '' } else { 's' })
}

function Update-Tabs {
    $ui = $script:UI
    if (-not $ui) { return }
    $items = @(
        [pscustomobject]@{ Key = 'Fav'; Name = 'Favourites'; Count = $script:Favs.Count }
        [pscustomobject]@{ Key = 'UK'; Name = 'UK stations'; Count = $script:UK.Count }
        [pscustomobject]@{ Key = 'Find'; Name = 'Search the world'; Count = $script:Found.Count }
        [pscustomobject]@{ Key = 'Recent'; Name = 'Recently played'; Count = $script:Recent.Count }
    )
    foreach ($i in $items) { if ($i.Count -eq 0) { $i.Count = '' } }
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = $items
    $ui.LstTabs.SelectedItem = $items | Where-Object { $_.Key -eq $script:Tab } | Select-Object -First 1
    $script:TabsLoading = $false
    Show-Summary
}

function Start-UKList([switch]$Fresh) {
    <# The most popular UK stations (kept for a day in the Station list folder). #>
    $cache = Join-Path $script:CacheDir 'uk.json'
    if (-not $Fresh -and (Test-Path -LiteralPath $cache) -and (Get-Item -LiteralPath $cache).LastWriteTime -gt (Get-Date).AddHours(-24)) {
        try {
            $list = [IrCore.Store]::ParseCache([IO.File]::ReadAllText($cache, [Text.Encoding]::UTF8))
            if ($list.Count) { Set-UKList $list ((Get-Item -LiteralPath $cache).LastWriteTime); return }
        } catch { Write-AppLog "uk.json couldn't be read: $($_.Exception.Message)" }
    }
    if ($script:UKJob) { return }
    $script:UKJob = [IrCore.Net]::Api('/json/stations/search?countrycode=GB&hidebroken=true&order=clickcount&reverse=true&limit=800')
    Show-Work 'Getting the UK stations from radio-browser.info...'
    Show-Stations
    $script:JobTimer.Start()
}

function Set-UKList($List, [datetime]$When) {
    $script:UK.Clear()
    foreach ($s in $List) { $script:UK.Add($s) }
    $script:UKNote = "The station list couldn't be fetched."
    $script:UI.TxtUKNote.Text = "From radio-browser.info, $(if ($When.Date -eq (Get-Date).Date) { 'today at ' + $When.ToString('HH:mm') } else { $When.ToString('d MMM HH:mm') })"
    Update-FavMarks
    if ($script:Current) { Set-PlayingMark $(if ($script:Want) { $script:Current.Id } else { '' }) }
    Update-Tabs
    if ($script:Tab -eq 'UK') { Show-Stations }
}

function Start-Find {
    $ui = $script:UI
    $name = $ui.TxtName.Text.Trim(); $genre = $ui.TxtGenre.Text.Trim()
    $country = if ($ui.CmbCountry.SelectedItem) { $ui.CmbCountry.SelectedItem.Code } else { '' }
    if (-not $name -and -not $genre -and -not $country) { Set-Status 'Type a name or a kind of music, or pick a country, first.' 'Warn'; return }
    $q = 'hidebroken=true&order=clickcount&reverse=true&limit=400'
    if ($name) { $q += '&name=' + [Uri]::EscapeDataString($name) }
    if ($genre) { $q += '&tag=' + [Uri]::EscapeDataString($genre.ToLowerInvariant()) }
    if ($country) { $q += '&countrycode=' + $country }
    $script:Settings.SearchName = $name; $script:Settings.SearchGenre = $genre; $script:Settings.SearchCountry = $country
    $script:FindWhat = (@($name, $genre, $(if ($ui.CmbCountry.SelectedItem -and $country) { $ui.CmbCountry.SelectedItem.Name })) | Where-Object { $_ }) -join ', '
    $script:Found.Clear()
    $script:FindJob = [IrCore.Net]::Api("/json/stations/search?$q")
    Show-Work "Searching for $($script:FindWhat)..."
    Update-Tabs
    Show-Stations
    $script:JobTimer.Start()
}

function Start-Countries {
    $cache = Join-Path $script:CacheDir 'countries.json'
    if ((Test-Path -LiteralPath $cache) -and (Get-Item -LiteralPath $cache).LastWriteTime -gt (Get-Date).AddDays(-7)) {
        try { Set-Countries ([IO.File]::ReadAllText($cache, [Text.Encoding]::UTF8)); return } catch { Write-AppLog "countries.json couldn't be read: $($_.Exception.Message)" }
    }
    if ($script:CountryJob) { return }
    $script:CountryJob = [IrCore.Net]::Api('/json/countries')
    $script:JobTimer.Start()
}

function Set-Countries([string]$Json) {
    $list = [IrCore.Directory]::Countries($Json)
    $any = New-Object IrCore.Country; $any.Code = ''; $any.Name = 'Any country'
    $all = @($any) + @($list)
    $ui = $script:UI
    $ui.CmbCountry.ItemsSource = $all
    $ui.CmbCountry.DisplayMemberPath = 'Label'
    $want = $script:Settings.SearchCountry
    $ui.CmbCountry.SelectedItem = $all | Where-Object { $_.Code -eq $want } | Select-Object -First 1
    if (-not $ui.CmbCountry.SelectedItem) { $ui.CmbCountry.SelectedIndex = 0 }
    $script:Countries = $all
}

function Update-Jobs {
    <# Checks the station-list requests running in the background. #>
    $ui = $script:UI
    $j = $script:UKJob
    if ($j -and $j.Done) {
        $script:UKJob = $null
        if ($j.Error) {
            Write-AppLog "UK list: $($j.Error)"
            $script:UKNote = "The station list (radio-browser.info) couldn't be reached: $($j.Error)`n`nCheck the internet connection, then press Refresh. Your favourites still work."
            Set-Status "The UK stations couldn't be fetched: $($j.Error)" 'Bad'
            Show-Stations
        } else {
            try {
                $list = [IrCore.Directory]::Parse($j.Text)
                [IO.File]::WriteAllText((Join-Path $script:CacheDir 'uk.json'), [IrCore.Store]::ToJson($list), (New-Object Text.UTF8Encoding $false))
                Set-UKList $list (Get-Date)
                Set-Status ('{0:N0} UK stations.' -f $list.Count)
            } catch { Write-AppLog "UK list: $($_.Exception.Message)"; Set-Status "The UK station list couldn't be read: $($_.Exception.Message)" 'Bad' }
        }
    }
    $j = $script:FindJob
    if ($j -and $j.Done) {
        $script:FindJob = $null
        if ($j.Error) {
            $script:FoundNote = "The station list (radio-browser.info) couldn't be reached: $($j.Error)`n`nCheck the internet connection and try again."
            Set-Status "The search couldn't be done: $($j.Error)" 'Bad'
        } else {
            try {
                foreach ($s in [IrCore.Directory]::Parse($j.Text)) { $script:Found.Add($s) }
                Update-FavMarks
                if ($script:Want -and $script:Current) { Set-PlayingMark $script:Current.Id }
                $script:FoundNote = "No stations found for $($script:FindWhat). Try fewer or shorter words."
                Set-Status ('{0:N0} station{1} found for {2}.' -f $script:Found.Count, $(if ($script:Found.Count -eq 1) { '' } else { 's' }), $script:FindWhat)
            } catch { Set-Status "The search results couldn't be read: $($_.Exception.Message)" 'Bad' }
        }
        Update-Tabs
        if ($script:Tab -eq 'Find') { Show-Stations }
    }
    $j = $script:CountryJob
    if ($j -and $j.Done) {
        $script:CountryJob = $null
        if (-not $j.Error) {
            try {
                [IO.File]::WriteAllText((Join-Path $script:CacheDir 'countries.json'), $j.Text, (New-Object Text.UTF8Encoding $false))
                Set-Countries $j.Text
            } catch { Write-AppLog "countries: $($_.Exception.Message)" }
        } else { Write-AppLog "countries: $($j.Error)" }
    }
    $busy = @($script:UKJob, $script:FindJob) | Where-Object { $_ }
    if (-not $busy) { $ui.WorkPanel.Visibility = 'Collapsed' }
    if (-not $busy -and -not $script:CountryJob) { $script:JobTimer.Stop() }
}

function Show-Work([string]$Text) {
    $script:UI.WorkLabel.Text = $Text
    $script:UI.WorkPanel.Visibility = 'Visible'
}

function Move-Favourite([int]$By) {
    $s = $script:UI.LstStations.SelectedItem
    if (-not $s -or $script:Tab -ne 'Fav') { return }
    $i = $script:Favs.IndexOf($s); $j = $i + $By
    if ($i -lt 0 -or $j -lt 0 -or $j -ge $script:Favs.Count) { return }
    $script:Favs.RemoveAt($i); $script:Favs.Insert($j, $s)
    Save-Favs
    Show-Stations
    $script:UI.LstStations.SelectedItem = $s
    $script:UI.LstStations.ScrollIntoView($s)
}

function Rename-Favourite {
    $s = $script:UI.LstStations.SelectedItem
    if (-not $s) { Set-Status 'Pick a station first.' 'Warn'; return }
    $n = Read-AppText -Text "A new name for $($s.Name):" -Title 'Rename' -Value $s.Name -YesText 'Rename'
    if ($null -eq $n -or -not $n.Trim()) { return }
    $s.Name = $n.Trim(); $s.Refresh()
    Save-Favs
    if ($script:Current -and $script:Current.Id -eq $s.Id) { $script:Current.Name = $s.Name; $script:Current.Refresh(); Show-NowPlaying }
    Show-Stations
}

function Remove-Favourite {
    $s = $script:UI.LstStations.SelectedItem
    if (-not $s) { Set-Status 'Pick a station first.' 'Warn'; return }
    if (-not (Show-AppMessage "Take $($s.Name) out of your favourites?" -YesText 'Remove' -NoText 'Cancel')) { return }
    Switch-Favourite $s
}

function Add-OwnStation {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="560" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}" Title="Add your own station">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock TextWrapping="Wrap" LineHeight="21" Text="For a station that isn't in the list: its stream address (often on the station's website as &quot;listen in another player&quot;), or a .pls, .m3u or .m3u8 link."/>
    <TextBlock Text="Address" FontWeight="SemiBold" Margin="0,14,0,6"/>
    <DockPanel>
      <Button x:Name="ClearUrl" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="Url" Height="34"/>
    </DockPanel>
    <TextBlock Text="Name" FontWeight="SemiBold" Margin="0,12,0,6"/>
    <DockPanel>
      <Button x:Name="ClearName" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="StName" Height="34"/>
    </DockPanel>
    <TextBlock x:Name="Note" Foreground="{Bad}" TextWrapping="Wrap" Margin="0,10,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="Ok" Content="Add to favourites" Style="{StaticResource Accent}" IsDefault="True"/>
      <Button x:Name="Cancel" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $script:Window
    $url = $w.FindName('Url'); $name = $w.FindName('StName'); $note = $w.FindName('Note')
    $cu = $w.FindName('ClearUrl'); $cn = $w.FindName('ClearName')
    $cu.IsEnabled = $false; $cn.IsEnabled = $false
    $url.Add_TextChanged({ $cu.IsEnabled = [bool]$url.Text })
    $name.Add_TextChanged({ $cn.IsEnabled = [bool]$name.Text })
    $cu.Add_Click({ $url.Text = ''; [void]$url.Focus() })
    $cn.Add_Click({ $name.Text = ''; [void]$name.Focus() })
    $url.Add_LostFocus({ if (-not $name.Text -and $url.Text -match '^https?://') { $name.Text = [IrCore.Store]::NameFromUrl($url.Text.Trim()) } })
    $script:NewStation = $null
    $w.FindName('Ok').Add_Click({
        $u = $url.Text.Trim()
        if ($u -notmatch '^https?://\S+$') { $note.Text = 'The address should start with http:// or https://.'; $note.Visibility = 'Visible'; return }
        $n = if ($name.Text.Trim()) { $name.Text.Trim() } else { [IrCore.Store]::NameFromUrl($u) }
        $script:NewStation = [IrCore.Store]::NewOwn($n, $u)
        $w.Close()
    })
    $w.FindName('Cancel').Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ [void]$url.Focus() })
    [void]$w.ShowDialog()
    $s = $script:NewStation
    if (-not $s) { return }
    $s.Fav = $true
    $script:Favs.Add($s)
    Save-Favs
    Update-FavMarks
    $script:Tab = 'Fav'
    Update-Tabs; Show-Stations
    $script:UI.LstStations.SelectedItem = $s; $script:UI.LstStations.ScrollIntoView($s)
    Set-Status "Added $($s.Name) to your favourites. Double-click it to try it." 'Good'
}

function Import-Stations {
    $d = New-Object Microsoft.Win32.OpenFileDialog
    $d.Title = 'Import stations'
    $d.Filter = 'Station lists (*.m3u;*.m3u8;*.pls)|*.m3u;*.m3u8;*.pls|All files (*.*)|*.*'
    if (-not $d.ShowDialog($script:Window)) { return }
    $text = [IO.File]::ReadAllText($d.FileName)
    $list = [IrCore.Store]::ReadPlaylist($text)
    if ($text -match '#EXT-X-') { [void](Show-AppMessage "That file is a stream, not a list of stations. Use Add your own... with its web address instead."); return }
    $ids = Get-FavIds
    $added = 0
    foreach ($s in $list) {
        if ($ids.Contains('url:' + $s.Url.TrimEnd('/'))) { continue }
        $s.Fav = $true; $script:Favs.Add($s); [void]$ids.Add('url:' + $s.Url.TrimEnd('/')); $added++
    }
    if ($added) { Save-Favs; Update-FavMarks; $script:Tab = 'Fav'; Update-Tabs; Show-Stations }
    $skip = $list.Count - $added
    Set-Status ("Imported {0} station{1}{2}." -f $added, $(if ($added -eq 1) { '' } else { 's' }), $(if ($skip) { " ($skip already in your favourites)" } else { '' })) $(if ($added) { 'Good' } else { 'Soft' })
    if (-not $list.Count) { [void](Show-AppMessage "No stations were found in that file.") }
}

function Export-Stations {
    if (-not $script:Favs.Count) { Set-Status 'There are no favourites to export yet.' 'Warn'; return }
    $d = New-Object Microsoft.Win32.SaveFileDialog
    $d.Title = 'Export favourites'
    $d.FileName = 'Radio favourites.m3u8'
    $d.Filter = 'Playlist (*.m3u8)|*.m3u8|Playlist (*.m3u)|*.m3u'
    if (-not $d.ShowDialog($script:Window)) { return }
    [IO.File]::WriteAllText($d.FileName, [IrCore.Store]::WritePlaylist($script:Favs), (New-Object Text.UTF8Encoding $false))
    Set-Status "Saved $($script:Favs.Count) favourites to $($d.FileName)." 'Good'
}

function Clear-Recent {
    if (-not $script:Recent.Count) { return }
    if (-not (Show-AppMessage 'Empty the Recently played list?' -YesText 'Clear list' -NoText 'Cancel')) { return }
    $script:Recent.Clear(); Save-Recent; Update-Tabs; Show-Stations
}
#endregion LISTS

#region NOW-PLAYING
# ---------------------------------------------------------------------------
#  The dial: what's playing, the song, the level bars and the controls
# ---------------------------------------------------------------------------
$script:Bars = @()
$script:Rnd = New-Object Random

function Show-NowPlaying {
    $ui = $script:UI
    if (-not $ui) { return }
    $st = $script:Current
    if (-not $st) {
        $ui.TxtNowName.Text = 'Nothing playing'
        $ui.TxtNowShow.Text = 'Pick a station and press Play, or double-click it.'
        $ui.TxtNowSong.Text = ''; $ui.TxtNowSong.Visibility = 'Collapsed'; $ui.TxtNowInfo.Text = ''; $ui.TxtNowShow.Visibility = 'Visible'
        $ui.NowLogo.Source = Get-AssetImage 'Internet-Radio-Player.png'; $ui.NowInitials.Text = ''
        $ui.BtnFav.IsEnabled = $false; $ui.BtnNowWeb.IsEnabled = $false
    } else {
        $ui.TxtNowName.Text = $st.Name
        $ui.TxtNowInfo.Text = (@($(if ($st.Codec -and $st.Codec -ne 'UNKNOWN') { $st.Codec }), $(if ($st.Bitrate) { "$($st.Bitrate)k" }), $st.Country) | Where-Object { $_ }) -join '  ·  '
        $ui.NowInitials.Text = $st.Initials
        $ui.NowLogo.Source = $st.Logo
        if (-not $st.Logo) { [IrCore.Logos]::Want($st) }
        $ui.BtnFav.IsEnabled = $true
        $ui.BtnFav.Content = $st.Star
        $ui.BtnFav.ToolTip = if ($st.Fav) { 'In your favourites: click to take it out' } else { 'Add to your favourites' }
        $ui.BtnNowWeb.IsEnabled = $st.Homepage -match '^https?://'
        Show-OnNow
    }
    $ui.TxtPlayIcon.Text = if ($script:Want) { [string][char]0xE71A } else { [string][char]0xE768 }
    $ui.TxtPlayWord.Text = if ($script:Want) { 'Stop' } else { 'Play' }
}

function Show-OnNow {
    $ui = $script:UI; $w = $script:Watch
    $show = if ($w -and $w.Show) { $w.Show } elseif ($w -and $w.StreamName -and $w.StreamName -ne $script:Current.Name) { $w.StreamName } else { '' }
    if (-not $script:Want) { $show = '' }
    $song = if ($script:Want -and $script:LastSong) { $script:LastSong } else { '' }
    if ($ui.TxtNowShow.Text -ne $show) { $ui.TxtNowShow.Text = $show; $ui.TxtNowShow.Visibility = if ($show) { 'Visible' } else { 'Collapsed' } }
    if ($ui.TxtNowSong.Text -ne $song) { $ui.TxtNowSong.Text = $song; $ui.TxtNowSong.Visibility = if ($song) { 'Visible' } else { 'Collapsed' } }
}

function Show-Lamp([string]$State) {
    $ui = $script:UI
    $st = $script:Current
    if ($st -and -not $ui.NowLogo.Source -and $st.Logo) { $ui.NowLogo.Source = $st.Logo }
    $ui.NowInitials.Visibility = if ($ui.NowLogo.Source -or -not $st) { 'Collapsed' } else { 'Visible' }
    $ui.NowLogoBox.Visibility = if ($ui.NowLogo.Source) { 'Visible' } else { 'Collapsed' }
    $word = if (-not $script:Want) { 'OFF AIR' } elseif ($State -eq 'Playing') { 'ON AIR' } elseif ($State -eq 'Paused') { 'PAUSED' } else { 'TUNING IN' }
    if ($ui.TxtLamp.Text -ne $word) {
        $ui.TxtLamp.Text = $word
        $on = $word -eq 'ON AIR'
        $ui.Lamp.Fill = if ($on) { Get-Brush 'Glow' } else { Get-Brush 'DialSoft' }
        $ui.Lamp.Opacity = if ($on) { 1 } else { 0.5 }
        $ui.TxtLamp.Foreground = if ($on) { Get-Brush 'Glow' } else { Get-Brush 'DialSoft' }
    }
    if ($st -and ($script:Watch -or -not $script:Want)) { Show-OnNow }
    # Level bars: they move while the radio plays (for show: Windows doesn't give the real level)
    $live = $script:Want -and $State -eq 'Playing' -and -not $script:Player.IsMuted
    $ui.BarPanel.Opacity = if ($live) { 1 } else { 0.35 }
    $i = 0
    foreach ($b in $script:Bars) {
        $target = if ($live) { 6 + $script:Rnd.Next(0, 40) * (0.55 + 0.45 * [Math]::Sin($i / 3.0 + [Environment]::TickCount / 600.0)) } else { 4 }
        $b.Height = [Math]::Max(4, $b.Height + ($target - $b.Height) * 0.45)
        $i++
    }
}

function Show-HeardState {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtNoHeard.Visibility = if ($script:Heard.Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtHeardCount.Text = if ($script:Heard.Count) { '{0:N0}' -f $script:Heard.Count } else { '' }
    $has = [bool]$ui.LstHeard.SelectedItem
    $ui.BtnCopySong.IsEnabled = $has; $ui.BtnYouTube.IsEnabled = $has
    $ui.BtnClearHeard.IsEnabled = $script:Heard.Count -gt 0
    Show-Summary
}

function Clear-Heard {
    if (-not (Show-AppMessage 'Empty the Songs heard list?' -YesText 'Clear list' -NoText 'Cancel')) { return }
    $script:Heard.Clear(); Save-Heard; Show-HeardState
}

function Open-Web([string]$Url) {
    if ($Url -match '^https?://') { Start-Process $Url } else { Set-Status "This station has no website in the list." 'Warn' }
}
#endregion NOW-PLAYING

# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1280" Height="820" MinWidth="1000" MinHeight="620" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnAddOwn" Content="Add your own..." Margin="0" ToolTip="Add a station that isn't in the list, by its web address"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Internet Radio Player" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnLook" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="1.15*" MinWidth="440"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*" MinWidth="420"/></Grid.ColumnDefinitions>

      <!-- Stations -->
      <DockPanel>
        <ListBox x:Name="LstTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" Margin="0,0,0,8" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                 ItemContainerStyle="{StaticResource Tabs}">
          <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          <ListBox.ItemTemplate><DataTemplate>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="{Binding Name}"/>
              <TextBlock Text="{Binding Count}" FontSize="12" FontWeight="Normal" Foreground="{Ink}" Opacity="0.7" VerticalAlignment="Center" Margin="6,1,0,0"/>
            </StackPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>

        <!-- Search the world -->
        <Border x:Name="FindTools" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,12" Margin="0,0,0,10" Visibility="Collapsed">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
            <TextBlock Text="Name" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,12,0"/>
            <TextBox x:Name="TxtName" Grid.Column="1" Height="32" ToolTip="Part of the station's name, such as Jazz FM or Radio Caroline"/>
            <Button x:Name="BtnClearName" Grid.Column="2" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" IsEnabled="False" ToolTip="Empty the box"/>
            <TextBlock Grid.Row="1" Text="Music" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,8,12,0"/>
            <TextBox x:Name="TxtGenre" Grid.Row="1" Grid.Column="1" Height="32" Margin="0,8,0,0" ToolTip="A kind of music or talk, such as jazz, 80s, classical or news"/>
            <Button x:Name="BtnClearGenre" Grid.Row="1" Grid.Column="2" Content="Clear" Style="{StaticResource Small}" Margin="8,8,0,0" IsEnabled="False" ToolTip="Empty the box"/>
            <TextBlock Grid.Row="2" Text="Country" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,8,12,0"/>
            <ComboBox x:Name="CmbCountry" Grid.Row="2" Grid.Column="1" Margin="0,8,0,0" ToolTip="Only stations from this country"/>
            <Button x:Name="BtnFind" Grid.Row="2" Grid.Column="2" Content="Search" Style="{StaticResource SmallAccent}" Margin="8,8,0,0" ToolTip="Find stations (Enter)"/>
          </Grid>
        </Border>

        <!-- UK quick picks -->
        <DockPanel x:Name="UKTools" DockPanel.Dock="Top" Margin="0,0,0,4">
          <StackPanel DockPanel.Dock="Right" VerticalAlignment="Top" Orientation="Horizontal" Margin="8,0,0,0">
            <Button x:Name="BtnRefresh" Content="Refresh" Style="{StaticResource Small}" Margin="0" ToolTip="Get the UK station list again"/>
          </StackPanel>
          <ListBox x:Name="LstPicks" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled" ItemContainerStyle="{StaticResource Chips}">
            <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
        </DockPanel>

        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
          <TextBlock x:Name="TxtCount" DockPanel.Dock="Right" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="12,0,2,0"/>
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only the stations in this list with these words (name, kind of music, country or language). Ctrl+F"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find in this list" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>

        <Border x:Name="WorkPanel" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,10" Margin="0,0,0,10" Visibility="Collapsed">
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="WorkLabel" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
            <ProgressBar IsIndeterminate="True" Height="6" Margin="0,8,0,0" Foreground="{Accent}" Background="{Band}" BorderThickness="0"/>
          </StackPanel>
        </Border>

        <DockPanel DockPanel.Dock="Bottom" Margin="0,10,0,0">
          <TextBlock x:Name="TxtUKNote" DockPanel.Dock="Right" Foreground="{Soft}" FontSize="11.5" VerticalAlignment="Center" Margin="10,0,0,0"/>
          <WrapPanel>
            <Button x:Name="BtnPlayPick" Style="{StaticResource Accent}" ToolTip="Play the picked station (or double-click it)">
              <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE768;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Play"/></StackPanel>
            </Button>
            <Button x:Name="BtnWebsite" Content="Station's website" ToolTip="Open the picked station's own web page"/>
            <StackPanel x:Name="FavTools" Orientation="Horizontal" Visibility="Collapsed">
              <Button x:Name="BtnUp" Content="Up" Style="{StaticResource Small}" VerticalAlignment="Center"/>
              <Button x:Name="BtnDown" Content="Down" Style="{StaticResource Small}" VerticalAlignment="Center"/>
              <Button x:Name="BtnRename" Content="Rename..." Style="{StaticResource Small}" VerticalAlignment="Center"/>
              <Button x:Name="BtnRemove" Content="Remove" Style="{StaticResource Small}" VerticalAlignment="Center"/>
              <Button x:Name="BtnImport" Content="Import..." Style="{StaticResource Small}" VerticalAlignment="Center" ToolTip="Add the stations in a .m3u, .m3u8 or .pls file"/>
              <Button x:Name="BtnExport" Content="Export..." Style="{StaticResource Small}" VerticalAlignment="Center" Margin="0" ToolTip="Save your favourites as an .m3u8 playlist (VLC and other players open it)"/>
            </StackPanel>
            <Button x:Name="BtnClearRecent" Content="Clear list" Style="{StaticResource Small}" VerticalAlignment="Center" Visibility="Collapsed"/>
          </WrapPanel>
        </DockPanel>

        <Border Style="{StaticResource Card}" Padding="6">
          <Grid>
            <TextBlock x:Name="TxtNoStations" Foreground="{Soft}" TextWrapping="Wrap" Margin="10,8" LineHeight="20"/>
            <ListBox x:Name="LstStations" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling" ScrollViewer.CanContentScroll="True">
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel ToolTip="{Binding Tip}">
                  <Grid DockPanel.Dock="Left" Width="40" Height="40" Margin="0,0,12,0" VerticalAlignment="Center">
                    <Border x:Name="Tile" CornerRadius="8" Background="{Accent}">
                      <TextBlock Text="{Binding Initials}" Foreground="{AccentInk}" FontWeight="SemiBold" FontSize="13" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    </Border>
                    <Border x:Name="LogoBox" CornerRadius="8" Background="#FFFFFF" BorderBrush="{Line}" BorderThickness="1" Visibility="Collapsed">
                      <Image Source="{Binding Logo}" Margin="3" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"/>
                    </Border>
                  </Grid>
                  <Button DockPanel.Dock="Right" Tag="{Binding}" Content="{Binding Star}" FontFamily="Segoe MDL2 Assets" FontSize="16" Foreground="{Gold}" Background="Transparent" BorderThickness="0"
                          Padding="8,6" Margin="8,0,0,0" VerticalAlignment="Center" Cursor="Hand" ToolTip="Favourite: click to add or take out">
                    <Button.Template><ControlTemplate TargetType="Button"><Border x:Name="B" Background="Transparent" CornerRadius="6" Padding="{TemplateBinding Padding}"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                      <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Button.Template>
                  </Button>
                  <Border x:Name="OnAir" DockPanel.Dock="Right" CornerRadius="4" Background="{Glow}" Padding="6,1" Margin="8,0,0,0" VerticalAlignment="Center" Visibility="Collapsed">
                    <TextBlock Text="ON AIR" FontSize="10" FontWeight="Bold" Foreground="#1B1500"/>
                  </Border>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock x:Name="StName" Text="{Binding Name}" FontWeight="SemiBold" FontSize="14.5" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                  </StackPanel>
                </DockPanel>
                <DataTemplate.Triggers>
                  <DataTrigger Binding="{Binding HasLogo}" Value="True"><Setter TargetName="LogoBox" Property="Visibility" Value="Visible"/><Setter TargetName="Tile" Property="Visibility" Value="Collapsed"/></DataTrigger>
                  <DataTrigger Binding="{Binding Playing}" Value="True"><Setter TargetName="OnAir" Property="Visibility" Value="Visible"/><Setter TargetName="StName" Property="Foreground" Value="{Accent}"/></DataTrigger>
                </DataTemplate.Triggers>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </Border>
      </DockPanel>

      <!-- The dial: now playing -->
      <Grid Grid.Column="2">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
        <Border CornerRadius="10" Background="{Dial}" BorderBrush="{DialLine}" BorderThickness="1" Padding="20,18,20,16">
          <StackPanel>
            <DockPanel>
              <Grid DockPanel.Dock="Left" Width="116" Height="116" Margin="0,0,18,0" VerticalAlignment="Top">
                <Border CornerRadius="12" Background="{Accent}">
                  <TextBlock x:Name="NowInitials" Foreground="{AccentInk}" FontWeight="SemiBold" FontSize="34" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <Border x:Name="NowLogoBox" CornerRadius="12" Background="#FFFFFF" ClipToBounds="True">
                  <Image x:Name="NowLogo" Margin="8" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"/>
                </Border>
              </Grid>
              <StackPanel VerticalAlignment="Top">
                <StackPanel Orientation="Horizontal">
                  <Ellipse x:Name="Lamp" Width="9" Height="9" VerticalAlignment="Center" Margin="0,1,8,0"/>
                  <TextBlock x:Name="TxtLamp" FontSize="11.5" FontWeight="Bold" VerticalAlignment="Center"/>
                </StackPanel>
                <TextBlock x:Name="TxtNowName" Foreground="{DialInk}" FontSize="22" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,6,0,0"/>
                <TextBlock x:Name="TxtNowShow" Foreground="{DialSoft}" FontSize="13" TextWrapping="Wrap" Margin="0,3,0,0"/>
                <TextBlock x:Name="TxtNowSong" Foreground="{Glow}" FontSize="15.5" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,8,0,0"/>
                <TextBlock x:Name="TxtNowInfo" Foreground="{DialSoft}" FontSize="12" Margin="0,6,0,0"/>
              </StackPanel>
            </DockPanel>
            <StackPanel x:Name="BarPanel" Orientation="Horizontal" Height="48" Margin="0,16,0,0" HorizontalAlignment="Left" VerticalAlignment="Bottom"/>
            <DockPanel Margin="0,14,0,0">
              <Button x:Name="BtnPlay" Style="{StaticResource GlowButton}" MinWidth="108" ToolTip="Play or stop (Space)">
                <StackPanel Orientation="Horizontal"><TextBlock x:Name="TxtPlayIcon" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock x:Name="TxtPlayWord"/></StackPanel>
              </Button>
              <Button x:Name="BtnFav" Style="{StaticResource DialIcon}" Foreground="{Glow}"/>
              <Button x:Name="BtnNowWeb" Style="{StaticResource DialIcon}" Content="&#xE774;" ToolTip="The station's website"/>
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                <Button x:Name="BtnMute" Style="{StaticResource DialIcon}"/>
                <Slider x:Name="SldVolume" Width="130" Minimum="0" Maximum="100" VerticalAlignment="Center" ToolTip="Volume (+ and -)"/>
              </StackPanel>
            </DockPanel>
            <Border Height="1" Background="{DialLine}" Margin="0,14,0,12" Opacity="0.9"/>
            <DockPanel>
              <TextBlock Text="&#xE708;" FontFamily="Segoe MDL2 Assets" Foreground="{DialSoft}" VerticalAlignment="Center" Margin="0,0,8,0"/>
              <TextBlock Text="Sleep" Foreground="{DialSoft}" FontSize="13" VerticalAlignment="Center" Margin="0,0,10,0"/>
              <ComboBox x:Name="CmbSleep" Width="110" SelectedIndex="0" ToolTip="Stop the radio by itself after a while (it fades out)">
                <ComboBoxItem Content="Off"/><ComboBoxItem Content="15 min"/><ComboBoxItem Content="30 min"/><ComboBoxItem Content="45 min"/><ComboBoxItem Content="1 hour"/><ComboBoxItem Content="90 min"/><ComboBoxItem Content="2 hours"/>
              </ComboBox>
              <TextBlock x:Name="TxtSleep" Foreground="{Glow}" FontSize="12.5" VerticalAlignment="Center" Margin="10,0,0,0"/>
              <CheckBox x:Name="ChkPlayOnStart" Content="Play the last station when the app opens" Foreground="{DialSoft}" FontSize="12.5" HorizontalAlignment="Right" VerticalAlignment="Center"/>
            </DockPanel>
          </StackPanel>
        </Border>

        <Border Grid.Row="1" Style="{StaticResource Card}" Padding="14,10" Margin="0,12,0,0">
          <DockPanel>
            <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
              <TextBlock Text="Songs heard" FontWeight="SemiBold" FontSize="15"/>
              <TextBlock x:Name="TxtHeardCount" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="10,1,0,0"/>
            </StackPanel>
            <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
              <Button x:Name="BtnCopySong" Content="Copy" Style="{StaticResource Small}" ToolTip="Put the picked song's name on the clipboard"/>
              <Button x:Name="BtnYouTube" Content="Find on YouTube" Style="{StaticResource Small}" ToolTip="Look the picked song up on YouTube"/>
              <Button x:Name="BtnClearHeard" Content="Clear list" Style="{StaticResource Small}" Margin="0"/>
            </WrapPanel>
            <Grid Margin="0,8,0,0">
              <TextBlock x:Name="TxtNoHeard" Text="Songs the stations play show here, when the station sends their names." Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="4,4"/>
              <ListBox x:Name="LstHeard" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.IsVirtualizing="True">
                <ListBox.ItemContainerStyle>
                  <Style TargetType="ListBoxItem" BasedOn="{StaticResource {x:Type ListBoxItem}}"><Setter Property="Margin" Value="0"/></Style>
                </ListBox.ItemContainerStyle>
                <ListBox.ItemTemplate><DataTemplate>
                  <DockPanel Margin="-4,-3">
                    <TextBlock DockPanel.Dock="Left" Width="54" Foreground="{Soft}" FontSize="12.5" Text="{Binding When}" VerticalAlignment="Center"/>
                    <TextBlock DockPanel.Dock="Right" Foreground="{Soft}" FontSize="12" Text="{Binding Station}" MaxWidth="170" TextTrimming="CharacterEllipsis" Margin="10,0,0,0" VerticalAlignment="Center"/>
                    <TextBlock Text="{Binding Song}" FontSize="13.5" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                  </DockPanel>
                </DataTemplate></ListBox.ItemTemplate>
              </ListBox>
            </Grid>
          </DockPanel>
        </Border>
      </Grid>
    </Grid>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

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

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, [Math]::Max(1280, $area.Width * 0.72))
    $window.Height = [Math]::Min($area.Height, [Math]::Max(820, $area.Height * 0.82))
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
    $icon = Get-AppIcon
    if ($icon) { $window.Icon = $icon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnAddOwn', 'BtnLook', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'LstTabs', 'FindTools', 'TxtName', 'BtnClearName', 'TxtGenre', 'BtnClearGenre',
                   'CmbCountry', 'BtnFind', 'UKTools', 'BtnRefresh', 'LstPicks', 'TxtCount', 'BtnClearFind', 'TxtFind', 'TxtFindHint', 'WorkPanel', 'WorkLabel', 'TxtUKNote',
                   'BtnPlayPick', 'BtnWebsite', 'FavTools', 'BtnUp', 'BtnDown', 'BtnRename', 'BtnRemove', 'BtnImport', 'BtnExport', 'BtnClearRecent', 'TxtNoStations', 'LstStations',
                   'NowInitials', 'NowLogoBox', 'NowLogo', 'Lamp', 'TxtLamp', 'TxtNowName', 'TxtNowShow', 'TxtNowSong', 'TxtNowInfo', 'BarPanel', 'BtnPlay', 'TxtPlayIcon', 'TxtPlayWord',
                   'BtnFav', 'BtnNowWeb', 'BtnMute', 'SldVolume', 'CmbSleep', 'TxtSleep', 'ChkPlayOnStart', 'TxtHeardCount', 'BtnCopySong', 'BtnYouTube', 'BtnClearHeard', 'TxtNoHeard', 'LstHeard') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Internet-Radio-Player.png'

    # Level bars
    $glow = Get-Brush 'Glow'
    $script:Bars = foreach ($i in 1..32) {
        $r = New-Object Windows.Shapes.Rectangle
        $r.Width = 7; $r.Height = 4; $r.RadiusX = 2; $r.RadiusY = 2; $r.Fill = $glow; $r.Margin = '0,0,4,0'; $r.VerticalAlignment = 'Bottom'
        [void]$ui.BarPanel.Children.Add($r); $r
    }

    $script:Tick = New-Object Windows.Threading.DispatcherTimer
    $script:Tick.Interval = [TimeSpan]::FromMilliseconds(100)
    $script:Tick.Add_Tick({ try { Update-Player } catch { Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" } })
    $script:JobTimer = New-Object Windows.Threading.DispatcherTimer
    $script:JobTimer.Interval = [TimeSpan]::FromMilliseconds(200)
    $script:JobTimer.Add_Tick({ Invoke-Safely { Update-Jobs } })

    $setLook = { $ui.BtnLook.Content = switch ($script:Settings.Look) { 'Dark' { 'Look: Dark' } 'System' { 'Look: Auto' } default { 'Look: Light' } } }
    & $setLook
    $ui.BtnLook.ToolTip = 'Light, dark, or the same as Windows. Used the next time the app starts.'
    $ui.BtnLook.Add_Click({
        $script:Settings.Look = switch ($script:Settings.Look) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
        Save-AppSetting; & $setLook
        Set-Status 'Look saved. It is used the next time the app starts.'
    })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })

    # Lists
    $ui.LstStations.ItemsSource = $script:Shown
    $ui.LstTabs.Add_SelectionChanged({
        if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }
        $script:Tab = $ui.LstTabs.SelectedItem.Key
        Invoke-Safely {
            if ($script:Tab -eq 'Find' -and -not $script:Countries) { Start-Countries }
            if ($script:Tab -eq 'UK' -and -not $script:UK.Count -and -not $script:UKJob) { Start-UKList }
            Show-Stations
            if ($script:Tab -eq 'Find' -and -not $script:Found.Count) { [void]$ui.TxtName.Focus() }
        }
    })
    $ui.LstPicks.ItemsSource = $script:Picks
    $ui.LstPicks.SelectedItem = if ($script:Picks -contains $script:Settings.Pick) { $script:Settings.Pick } else { 'All' }
    $ui.LstPicks.Add_SelectionChanged({ if ($ui.LstPicks.SelectedItem) { $script:Settings.Pick = [string]$ui.LstPicks.SelectedItem; Invoke-Safely { Show-Stations } } })
    $ui.BtnRefresh.Add_Click({ Invoke-Safely { Start-UKList -Fresh } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; [void]$ui.TxtFind.Focus() })
    $ui.TxtFind.Add_TextChanged({ $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; Invoke-Safely { Show-Stations } })
    $ui.TxtName.Text = $script:Settings.SearchName; $ui.TxtGenre.Text = $script:Settings.SearchGenre
    $ui.BtnClearName.IsEnabled = [bool]$ui.TxtName.Text; $ui.BtnClearGenre.IsEnabled = [bool]$ui.TxtGenre.Text
    $ui.TxtName.Add_TextChanged({ $ui.BtnClearName.IsEnabled = [bool]$ui.TxtName.Text })
    $ui.TxtGenre.Add_TextChanged({ $ui.BtnClearGenre.IsEnabled = [bool]$ui.TxtGenre.Text })
    $ui.BtnClearName.Add_Click({ $ui.TxtName.Text = ''; [void]$ui.TxtName.Focus() })
    $ui.BtnClearGenre.Add_Click({ $ui.TxtGenre.Text = ''; [void]$ui.TxtGenre.Focus() })
    $ui.BtnFind.Add_Click({ Invoke-Safely { Start-Find } })
    foreach ($tb in $ui.TxtName, $ui.TxtGenre) { $tb.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { Invoke-Safely { Start-Find }; $e.Handled = $true } }) }
    $ui.LstStations.Add_SelectionChanged({ Show-ListButtons })
    $ui.LstStations.AddHandler([Windows.Controls.ScrollViewer]::ScrollChangedEvent, [Windows.Controls.ScrollChangedEventHandler]{ param($s, $e)
        Request-Logos ([int]$e.VerticalOffset) ([int]$e.ViewportHeight + 12) })
    $ui.LstStations.Add_MouseDoubleClick({ param($s, $e)
        if ($e.OriginalSource -is [Windows.FrameworkElement] -and $e.OriginalSource.TemplatedParent -is [Windows.Controls.Button]) { return }
        if ($ui.LstStations.SelectedItem) { Invoke-Safely { Start-Station $ui.LstStations.SelectedItem } } })
    $ui.LstStations.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return' -and $ui.LstStations.SelectedItem) { Invoke-Safely { Start-Station $ui.LstStations.SelectedItem }; $e.Handled = $true } })
    $ui.LstStations.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{ param($s, $e)
        $b = $e.OriginalSource
        if ($b -is [Windows.Controls.Button] -and $b.Tag -is [IrCore.Station]) { Invoke-Safely { Switch-Favourite $b.Tag }; $e.Handled = $true } })
    $ui.BtnPlayPick.Add_Click({ Invoke-Safely { Start-Station $ui.LstStations.SelectedItem } })
    $ui.BtnWebsite.Add_Click({ $s = $ui.LstStations.SelectedItem; if ($s) { Open-Web $s.Homepage } })
    $ui.BtnUp.Add_Click({ Invoke-Safely { Move-Favourite -1 } })
    $ui.BtnDown.Add_Click({ Invoke-Safely { Move-Favourite 1 } })
    $ui.BtnRename.Add_Click({ Invoke-Safely { Rename-Favourite } })
    $ui.BtnRemove.Add_Click({ Invoke-Safely { Remove-Favourite } })
    $ui.BtnImport.Add_Click({ Invoke-Safely { Import-Stations } })
    $ui.BtnExport.Add_Click({ Invoke-Safely { Export-Stations } })
    $ui.BtnClearRecent.Add_Click({ Invoke-Safely { Clear-Recent } })
    $ui.BtnAddOwn.Add_Click({ Invoke-Safely { Add-OwnStation } })

    # The dial
    $ui.BtnPlay.Add_Click({ Invoke-Safely { Switch-Play } })
    $ui.BtnFav.Add_Click({ if ($script:Current) { Invoke-Safely { Switch-Favourite $script:Current } } })
    $ui.BtnNowWeb.Add_Click({ if ($script:Current) { Open-Web $script:Current.Homepage } })
    $ui.SldVolume.Value = [double]$script:Settings.Volume
    $script:Player.Volume = $ui.SldVolume.Value / 100
    $ui.SldVolume.Add_ValueChanged({
        $script:Settings.Volume = [string][int]$ui.SldVolume.Value
        if (-not $script:SleepAt -or ($script:SleepAt - (Get-Date)).TotalSeconds -ge 20) { $script:Player.Volume = $ui.SldVolume.Value / 100 }
        if ($script:Player.IsMuted -and $ui.SldVolume.Value -gt 0) { Set-Mute $false }
    })
    Set-Mute ($script:Settings.Muted -eq 'True')
    $ui.BtnMute.Add_Click({ Set-Mute (-not $script:Player.IsMuted) })
    $ui.CmbSleep.Add_SelectionChanged({ if ($script:UI -and -not $script:SleepSetting) { Invoke-Safely { Set-Sleep } } })
    $ui.ChkPlayOnStart.IsChecked = $script:Settings.PlayOnStart -eq 'True'
    $ui.ChkPlayOnStart.Add_Click({ $script:Settings.PlayOnStart = [string][bool]$ui.ChkPlayOnStart.IsChecked; Save-AppSetting })

    # Songs heard
    $ui.LstHeard.ItemsSource = $script:Heard
    $ui.LstHeard.Add_SelectionChanged({ Show-HeardState })
    $ui.BtnCopySong.Add_Click({ $h = $ui.LstHeard.SelectedItem; if ($h) { [Windows.Clipboard]::SetText($h.Song); Set-Status "Copied: $($h.Song)" } })
    $ui.BtnYouTube.Add_Click({ $h = $ui.LstHeard.SelectedItem; if ($h) { Start-Process ('https://www.youtube.com/results?search_query=' + [Uri]::EscapeDataString($h.Song)) } })
    $ui.LstHeard.Add_MouseDoubleClick({ $h = $ui.LstHeard.SelectedItem; if ($h) { [Windows.Clipboard]::SetText($h.Song); Set-Status "Copied: $($h.Song)" } })
    $ui.BtnClearHeard.Add_Click({ Invoke-Safely { Clear-Heard } })

    # Keys: Space plays and stops, M mutes, + and - volume, Ctrl+F find (not while typing)
    $window.Add_PreviewKeyDown({ param($s, $e)
        if ($e.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control') { [void]$ui.TxtFind.Focus(); $ui.TxtFind.SelectAll(); $e.Handled = $true; return }
        if ($e.OriginalSource -is [Windows.Controls.TextBox] -or $e.OriginalSource -is [Windows.Controls.ComboBox] -or $e.OriginalSource -is [Windows.Controls.ComboBoxItem]) { return }
        switch ($e.Key) {
            'Space' { Invoke-Safely { Switch-Play }; $e.Handled = $true }
            'M' { Set-Mute (-not $script:Player.IsMuted); $e.Handled = $true }
            { $_ -in 'OemPlus', 'Add' } { $ui.SldVolume.Value = [Math]::Min(100, $ui.SldVolume.Value + 5); $e.Handled = $true }
            { $_ -in 'OemMinus', 'Subtract' } { $ui.SldVolume.Value = [Math]::Max(0, $ui.SldVolume.Value - 5); $e.Handled = $true }
        }
    })

    $window.Add_ContentRendered({ Invoke-Safely {
        Read-Lists
        $script:Tab = if ($script:Settings.Tab -in 'Fav', 'UK', 'Find', 'Recent') { $script:Settings.Tab } elseif ($script:Favs.Count) { 'Fav' } else { 'UK' }
        if ($script:Tab -eq 'Find') { $script:Tab = if ($script:Favs.Count) { 'Fav' } else { 'UK' } }   # the search results aren't kept
        $last = $script:Settings.LastStation
        if ($last) { $script:Current = @($script:Favs) + @($script:Recent) | Where-Object { $_.Id -eq $last } | Select-Object -First 1 }
        Update-Tabs
        Show-Stations
        Show-HeardState
        Show-NowPlaying
        Start-UKList
        $script:Tick.Start()
        if ($script:Current -and $script:Settings.PlayOnStart -eq 'True') { Start-Station $script:Current }
        elseif (-not $script:Favs.Count) { Set-Status 'Welcome! Double-click a station to play it, and click its star to keep it in your favourites.' }
    } })
    $window.Add_Closing({ param($s, $e)
        $script:Tick.Stop()
        Stop-Station -Quiet
        try { $script:Player.Dispose() } catch { Write-Verbose 'player gone' }
        $script:Settings.Tab = $script:Tab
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
