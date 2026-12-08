<#
    Veilo Apps - app installer for the Windows Package Manager (sidebar + checklist design).

    Run from any PowerShell window:
        irm https://veilonow.io/t | iex

    The app list lives in apps/apps.json in this repository. On machines without
    WPF (Server Core), it falls back to the text menu in apps/install.ps1.
#>

function Start-MyApps {
    $Base      = if ($env:VEILOAPPS_BASE) { $env:VEILOAPPS_BASE.TrimEnd('/') } elseif ($env:APPNEST_BASE) { $env:APPNEST_BASE.TrimEnd('/') } else { 'https://raw.githubusercontent.com/veilonow/appnest/main' }
    $RepoRaw   = "$Base/apps"
    $ScriptUrl = "$RepoRaw/gui.ps1"
    $AppsUrl   = "$RepoRaw/apps.json"

    # ---------- Started from the local copy (shortcut)? Get the latest version first ----------
    if ($PSCommandPath -and ($PSCommandPath -like "$env:ProgramData\VeiloApps\*" -or $PSCommandPath -like "$env:ProgramData\AppNest\*" -or $PSCommandPath -like "$env:ProgramData\SoftservTools\*") -and -not $env:VEILOAPPS_FRESH) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $new = Join-Path $env:TEMP 'VeiloApps-latest.ps1'
            Invoke-WebRequest -Uri "$ScriptUrl`?t=$([DateTime]::Now.Ticks)" -OutFile $new -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $ok = (Get-Item $new).Length -gt 20000 -and (Select-String -Path $new -Pattern 'function Start-MyApps' -Quiet)
            if ($ok -and (Get-FileHash $new).Hash -ne (Get-FileHash $PSCommandPath).Hash) {
                Copy-Item $new $PSCommandPath -Force
                $env:VEILOAPPS_FRESH = '1'
                & $PSCommandPath
                return
            }
        } catch {}
    }

    # ---------- Relaunch as admin in Windows PowerShell (needed for installs, restore points, WPF) ----------
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdmin   = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $isDesktop = $PSVersionTable.PSEdition -eq 'Desktop'
    $isSta     = [Threading.Thread]::CurrentThread.ApartmentState -eq 'STA'
    if (-not ($isAdmin -and $isDesktop -and $isSta)) {
        $file = $PSCommandPath
        if (-not $file) {
            $file = Join-Path $env:TEMP 'VeiloApps-gui.ps1'
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                Invoke-WebRequest -Uri $ScriptUrl -OutFile $file -UseBasicParsing -ErrorAction Stop
            } catch { Write-Host "Couldn't download Veilo Apps: $($_.Exception.Message)" -ForegroundColor Red; return }
        }
        Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'RemoteSigned', '-STA', '-File', "`"$file`"")
        return
    }

    try { Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase -ErrorAction Stop }
    catch {
        Write-Host 'This Windows has no graphical framework (WPF); opening the Veilo Apps text menu instead.' -ForegroundColor Yellow
        $env:VEILOAPPS_BASE = $Base
        $env:APPNEST_BASE = $Base
        Invoke-RestMethod "$RepoRaw/install.ps1" | Invoke-Expression
        return
    }

    # ---------- Make sure winget exists (installs it automatically if missing) ----------
    function Find-Winget {
        $c = Get-Command winget.exe -ErrorAction SilentlyContinue
        if ($c) { return $c.Source }
        try {
            $p = Resolve-Path "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe\winget.exe" -ErrorAction Stop |
                 Sort-Object { try { [version](($_.Path -split '_')[1]) } catch { [version]'0.0' } } -Descending |
                 Select-Object -First 1
            if ($p) { return $p.Path }
        } catch {}
        $null
    }

    $wingetExe = Find-Winget
    if (-not $wingetExe) {
        Write-Host 'winget not found - registering App Installer...' -ForegroundColor Cyan
        try { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop } catch {}
        $wingetExe = Find-Winget
    }
    if (-not $wingetExe) {
        Write-Host 'Installing winget from Microsoft (one time, about a minute)...' -ForegroundColor Cyan
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $ProgressPreference = 'SilentlyContinue'
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers | Out-Null
            Install-Module -Name Microsoft.WinGet.Client -Repository PSGallery -Force -Scope AllUsers -AllowClobber
            Import-Module Microsoft.WinGet.Client -Force
            Repair-WinGetPackageManager -AllUsers -Latest -Force
        } catch { Write-Host "winget setup failed: $($_.Exception.Message)" -ForegroundColor Red }
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') +
                    ";$env:LOCALAPPDATA\Microsoft\WindowsApps"
        $wingetExe = Find-Winget
    }
    if (-not $wingetExe) {
        # Windows Server / LTSC: install winget and its dependencies straight from Microsoft's GitHub release
        Write-Host 'Installing winget and its dependencies from Microsoft GitHub (Windows Server / LTSC)...' -ForegroundColor Cyan
        try {
            $ProgressPreference = 'SilentlyContinue'
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $tmp = Join-Path $env:TEMP 'winget-setup'
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $rel = 'https://github.com/microsoft/winget-cli/releases/latest/download'
            Invoke-WebRequest "$rel/DesktopAppInstaller_Dependencies.zip" -OutFile "$tmp\deps.zip" -UseBasicParsing -ErrorAction Stop
            Invoke-WebRequest "$rel/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle" -OutFile "$tmp\winget.msixbundle" -UseBasicParsing -ErrorAction Stop
            Expand-Archive "$tmp\deps.zip" "$tmp\deps" -Force
            $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } elseif ([Environment]::Is64BitOperatingSystem) { 'x64' } else { 'x86' }
            Get-ChildItem "$tmp\deps" -Recurse -Filter *.appx |
                Where-Object { $_.FullName -match "\\$arch\\" -or $_.Name -match "_$arch" } |
                ForEach-Object {
                    Write-Host "  dependency: $($_.Name)" -ForegroundColor DarkGray
                    try { Add-AppxPackage -Path $_.FullName -ErrorAction Stop } catch { Write-Host "    $($_.Exception.Message)" -ForegroundColor DarkGray }
                }
            Add-AppxPackage -Path "$tmp\winget.msixbundle" -ErrorAction Stop
        } catch { Write-Host "Direct install failed: $($_.Exception.Message)" -ForegroundColor Red }
        $env:Path += ";$env:LOCALAPPDATA\Microsoft\WindowsApps"
        $wingetExe = Find-Winget
    }
    if (-not $wingetExe) {
        [Windows.MessageBox]::Show("winget could not be installed automatically.`n`nDownload App Installer from https://aka.ms/getwinget, open it, then run this again.", 'Veilo Apps') | Out-Null
        Start-Process 'https://aka.ms/getwinget'
        return
    }
    Write-Host "Using winget: $wingetExe" -ForegroundColor DarkGray

    # ---------- App list: local apps.json > GitHub apps.json > built-in fallback ----------
    $DefaultAppsJson = @'
[
  { "name": "LibreWolf", "id": "LibreWolf.LibreWolf",      "category": "Browsers",      "homepage": "https://librewolf.net",                       "default": false },
  { "name": "Telegram",  "id": "Telegram.TelegramDesktop", "category": "Communication", "homepage": "https://desktop.telegram.org",                "default": false },
  { "name": "7-Zip",     "id": "7zip.7zip",                "category": "Utilities",     "homepage": "https://www.7-zip.org",                       "default": false },
  { "name": "CCleaner",  "id": "Piriform.CCleaner",        "category": "Utilities",     "homepage": "https://www.ccleaner.com/ccleaner/download", "default": false }
]
'@
    $apps = $null
    if ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot 'apps.json'))) {
        $apps = Get-Content (Join-Path $PSScriptRoot 'apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    if (-not $apps) {
        try {
            $apps = Invoke-RestMethod -Uri "$AppsUrl`?t=$([DateTime]::Now.Ticks)" -TimeoutSec 10 -UseBasicParsing
            if ($apps -is [string]) { $apps = $apps | ConvertFrom-Json }
        } catch { $apps = $null }
    }
    if (-not $apps) { $apps = $DefaultAppsJson | ConvertFrom-Json }
    $apps = @($apps)

    # ---------- Window (sidebar + checklist design) ----------
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Veilo Apps" Width="1120" Height="760" MinWidth="860" MinHeight="560"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13"
        Background="{DynamicResource Bg}" Foreground="{DynamicResource Text}" UseLayoutRounding="True">
  <Window.Resources>
    <FontFamily x:Key="Icons">Segoe Fluent Icons, Segoe MDL2 Assets</FontFamily>

    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,0,4"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="B" CornerRadius="7" Background="Transparent" Padding="12,9">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/></Trigger>
              <Trigger Property="IsChecked" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Selected}"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Tab" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource Muted}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="B" CornerRadius="6" Background="Transparent" Padding="14,6" Margin="1">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/>
                <Setter Property="Foreground" Value="{DynamicResource Text}"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="B" Property="Background" Value="{DynamicResource TabOn}"/>
                <Setter Property="Foreground" Value="{DynamicResource TabOnText}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Background" Value="{DynamicResource Surface}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Border}"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="B" CornerRadius="8" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{DynamicResource Accent}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Accent}"/>
      <Setter Property="Foreground" Value="{DynamicResource OnAccent}"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="22,9"/>
    </Style>
    <Style x:Key="Link" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Muted}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="B" Background="Transparent" Padding="8,3" CornerRadius="5"><ContentPresenter/></Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="{DynamicResource Text}"/>
                <Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Toggle switch -->
    <Style x:Key="Switch" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Border x:Name="Track" Width="38" Height="20" CornerRadius="10" BorderThickness="1"
                    Background="{DynamicResource SurfaceAlt}" BorderBrush="{DynamicResource BorderStrong}">
              <Ellipse x:Name="Knob" Width="12" Height="12" HorizontalAlignment="Left" Margin="4,0,0,0" Fill="{DynamicResource Muted}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Track" Property="Background" Value="{DynamicResource Accent}"/>
                <Setter TargetName="Track" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                <Setter TargetName="Knob" Property="HorizontalAlignment" Value="Right"/>
                <Setter TargetName="Knob" Property="Margin" Value="0,0,3,0"/>
                <Setter TargetName="Knob" Property="Width" Value="14"/>
                <Setter TargetName="Knob" Property="Height" Value="14"/>
                <Setter TargetName="Knob" Property="Fill" Value="{DynamicResource OnAccent}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="8"/>
      <Setter Property="MinWidth" Value="8"/>
      <Setter Property="Height" Value="8"/>
      <Setter Property="MinHeight" Value="8"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Track x:Name="PART_Track" IsDirectionReversed="True">
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb"><Border CornerRadius="4" Background="{DynamicResource BorderStrong}"/></ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="224"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>

    <!-- Sidebar -->
    <Border Grid.Column="0" Background="{DynamicResource Side}" BorderBrush="{DynamicResource Border}" BorderThickness="0,0,1,0">
      <DockPanel Margin="16,22,16,16">
        <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="4,0,0,24">
          <Border Width="38" Height="38" CornerRadius="10" Background="{DynamicResource Accent}" Margin="0,0,12,0">
            <Grid>
              <TextBlock Text="&#xE896;" FontFamily="{StaticResource Icons}" FontSize="18" Foreground="{DynamicResource OnAccent}"
                         HorizontalAlignment="Center" VerticalAlignment="Center"/>
              <Image x:Name="LogoImg" Stretch="Uniform"/>
            </Grid>
          </Border>
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="AppTitle" Text="Veilo Apps" FontSize="17" FontWeight="SemiBold"/>
            <TextBlock Text="version 2" FontSize="11" Foreground="{DynamicResource Muted}"/>
          </StackPanel>
        </StackPanel>

        <Button x:Name="BtnTheme" DockPanel.Dock="Bottom" Style="{StaticResource Link}" HorizontalAlignment="Center" Margin="0,8,0,0">
          <StackPanel Orientation="Horizontal">
            <TextBlock x:Name="ThemeIcon" Text="&#xE706;" FontFamily="{StaticResource Icons}" Margin="0,2,9,0"/>
            <TextBlock x:Name="ThemeText" Text="Light theme"/>
          </StackPanel>
        </Button>

        <StackPanel>
          <RadioButton x:Name="NavInstall" GroupName="nav" Style="{StaticResource Nav}" IsChecked="True">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE896;" FontFamily="{StaticResource Icons}" Width="26" Margin="0,2,0,0"/><TextBlock Text="Install"/></StackPanel>
          </RadioButton>
          <RadioButton x:Name="NavTools" GroupName="nav" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE90F;" FontFamily="{StaticResource Icons}" Width="26" Margin="0,2,0,0"/><TextBlock Text="Windows tools"/></StackPanel>
          </RadioButton>
          <RadioButton x:Name="NavLog" GroupName="nav" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8FD;" FontFamily="{StaticResource Icons}" Width="26" Margin="0,2,0,0"/><TextBlock Text="Log"/></StackPanel>
          </RadioButton>
          <RadioButton x:Name="NavAbout" GroupName="nav" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE946;" FontFamily="{StaticResource Icons}" Width="26" Margin="0,2,0,0"/><TextBlock Text="About"/></StackPanel>
          </RadioButton>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Main -->
    <Grid Grid.Column="1" Margin="34,26,30,20">
      <Grid.RowDefinitions>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <!-- Install page -->
      <Grid x:Name="PageInstall">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>

        <DockPanel Grid.Row="0" Margin="0,0,0,14">
          <Border DockPanel.Dock="Right" Width="250" Height="34" CornerRadius="8" BorderThickness="1" VerticalAlignment="Center"
                  Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Border}">
            <Grid>
              <TextBlock Text="&#xE721;" FontFamily="{StaticResource Icons}" Foreground="{DynamicResource Muted}" Margin="11,0,0,0" VerticalAlignment="Center"/>
              <TextBlock x:Name="SearchHint" Text="Search apps" Foreground="{DynamicResource Muted}" Margin="34,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
              <TextBox x:Name="SearchBox" Margin="30,0,8,0" Background="Transparent" BorderThickness="0" VerticalAlignment="Center"
                       Foreground="{DynamicResource Text}" CaretBrush="{DynamicResource Text}"/>
            </Grid>
          </Border>
          <StackPanel>
            <TextBlock Text="Install on this PC" FontSize="26" FontWeight="SemiBold"/>
            <TextBlock x:Name="SubTitle" Text="Loading..." Foreground="{DynamicResource Muted}" Margin="0,3,0,0"/>
          </StackPanel>
        </DockPanel>

        <Border Grid.Row="1" HorizontalAlignment="Left" CornerRadius="9" BorderThickness="1" Padding="3" Margin="0,0,0,14"
                Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Border}">
          <ScrollViewer x:Name="TabScroll" HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Disabled">
            <StackPanel x:Name="TabBar" Orientation="Horizontal"/>
          </ScrollViewer>
        </Border>

        <DockPanel Grid.Row="2" Margin="4,0,4,8">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnAll" Style="{StaticResource Link}" Content="All"/>
            <Button x:Name="BtnNone" Style="{StaticResource Link}" Content="None"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
            <StackPanel>
              <StackPanel Orientation="Horizontal">
                <TextBlock x:Name="ListTitle" Text="All apps" FontWeight="SemiBold"/>
                <TextBlock x:Name="ListCount" Text="" FontWeight="SemiBold" Margin="10,0,0,0"/>
              </StackPanel>
              <Border Height="2" Background="{DynamicResource Text}" Margin="0,6,0,0" CornerRadius="1"/>
            </StackPanel>
            <TextBlock x:Name="ListHint" Text="Hover an app to see what it is" Foreground="{DynamicResource Muted}" Margin="22,0,0,8" VerticalAlignment="Center"/>
          </StackPanel>
        </DockPanel>

        <Border Grid.Row="3" CornerRadius="10" BorderThickness="1" ClipToBounds="True"
                Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Border}">
          <ScrollViewer x:Name="ListScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <StackPanel x:Name="AppList"/>
          </ScrollViewer>
        </Border>
      </Grid>

      <!-- Windows tools page -->
      <Grid x:Name="PageTools" Visibility="Collapsed">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
        <StackPanel Margin="0,0,0,18">
          <TextBlock Text="Windows tools" FontSize="26" FontWeight="SemiBold"/>
          <TextBlock Text="One-click fixes and settings for this PC." Foreground="{DynamicResource Muted}" Margin="0,3,0,0"/>
        </StackPanel>
        <Border Grid.Row="1" VerticalAlignment="Top" CornerRadius="10" BorderThickness="1" Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Border}">
          <StackPanel x:Name="ToolList"/>
        </Border>
      </Grid>

      <!-- Log page -->
      <Grid x:Name="PageLog" Visibility="Collapsed">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
        <DockPanel Margin="0,0,0,18">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnRefresh" Content="Refresh status" Margin="0,0,8,0"/>
            <Button x:Name="BtnUpdateAll" Content="Update everything on this PC"/>
          </StackPanel>
          <StackPanel>
            <TextBlock Text="Log" FontSize="26" FontWeight="SemiBold"/>
            <TextBlock Text="What winget and the installers are doing, live." Foreground="{DynamicResource Muted}" Margin="0,3,0,0"/>
          </StackPanel>
        </DockPanel>
        <Border Grid.Row="1" CornerRadius="10" BorderThickness="1" Background="{DynamicResource LogBg}" BorderBrush="{DynamicResource Border}" Padding="6">
          <TextBox x:Name="LogBox" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                   FontFamily="Cascadia Mono, Consolas" FontSize="12" Background="Transparent" Foreground="{DynamicResource Text}" BorderThickness="0" Padding="8"/>
        </Border>
      </Grid>

      <!-- About page -->
      <StackPanel x:Name="PageAbout" Visibility="Collapsed">
        <TextBlock Text="About" FontSize="26" FontWeight="SemiBold"/>
        <TextBlock Foreground="{DynamicResource Muted}" Margin="0,3,0,20" Text="Veilo Apps - install, update and remove your everyday Windows apps."/>
        <Border CornerRadius="10" BorderThickness="1" Padding="20" Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Border}">
          <StackPanel>
            <TextBlock TextWrapping="Wrap" LineHeight="21">
              Apps come from winget, the Microsoft Store, official GitHub releases or the maker's own installer.
              Nothing is bundled or re-hosted. Statuses are read from winget and Windows' list of installed programs.
            </TextBlock>
            <TextBlock Margin="0,14,0,0" Foreground="{DynamicResource Muted}" Text="Open source: github.com/veilonow/appnest"/>
            <TextBlock Margin="0,4,0,0" Foreground="{DynamicResource Muted}" Text="Run: irm veilonow.io/t | iex"/>
            <TextBlock x:Name="AboutWinget" Margin="0,4,0,0" Foreground="{DynamicResource Muted}" Text=""/>
          </StackPanel>
        </Border>
      </StackPanel>

      <!-- Bottom bar -->
      <Grid Grid.Row="1" Margin="0,16,0,0">
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <StackPanel VerticalAlignment="Center" Margin="0,0,24,0">
          <TextBlock x:Name="StatusText" Text="Ready" Margin="0,0,0,7"/>
          <ProgressBar x:Name="BusyBar" Height="5" BorderThickness="0" Foreground="{DynamicResource Accent}" Background="{DynamicResource SurfaceAlt}" Value="0"/>
        </StackPanel>
        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnUninstall" Content="Uninstall" Margin="0,0,8,0"/>
          <Button x:Name="BtnUpdate" Content="Update" Margin="0,0,8,0"/>
          <Button x:Name="BtnInstall" Style="{StaticResource Primary}" Content="Install selected"/>
        </StackPanel>
      </Grid>
    </Grid>
  </Grid>
</Window>
'@
    $win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    foreach ($n in 'AppTitle','BtnTheme','ThemeIcon','ThemeText','NavInstall','NavTools','NavLog','NavAbout','PageInstall','PageTools','PageLog','PageAbout',
                   'SearchBox','SearchHint','SubTitle','TabBar','TabScroll','BtnAll','BtnNone','ListTitle','ListCount','ListHint','AppList','ListScroll',
                   'ToolList','BtnRefresh','BtnUpdateAll','LogBox','AboutWinget','StatusText','BusyBar','BtnUninstall','BtnUpdate','BtnInstall') {
        Set-Variable -Name $n -Value $win.FindName($n)
    }
    try {
        $logo = New-Object Windows.Media.Imaging.BitmapImage
        $logo.BeginInit(); $logo.UriSource = [Uri]"$RepoRaw/veilo-apps.png"; $logo.EndInit()
        $win.FindName('LogoImg').Source = $logo
        $win.Icon = $logo
    } catch {}
    $buttons = New-Object System.Collections.ArrayList
    foreach ($b0 in @($BtnInstall, $BtnUpdate, $BtnUninstall, $BtnUpdateAll)) { [void]$buttons.Add($b0) }

    $wa = [System.Windows.SystemParameters]::WorkArea
    $win.Width  = [Math]::Min(1180, $wa.Width - 40)
    $win.Height = [Math]::Min(800, $wa.Height - 40)

    # ---------- Themes (dark / light) ----------
    function Use-Res($el, $prop, [string]$key) { $el.SetResourceReference($prop, $key) }
    $FG  = [Windows.Controls.TextBlock]::ForegroundProperty
    $BG  = [Windows.Controls.Border]::BackgroundProperty
    $BRD = [Windows.Controls.Border]::BorderBrushProperty
    function New-Brush([string]$hex) {
        $b = [Windows.Media.SolidColorBrush]::new([Windows.Media.Color][Windows.Media.ColorConverter]::ConvertFromString($hex))
        $b.Freeze()
        ,$b
    }
    $themes = @{
        dark  = [ordered]@{ Bg='#161A21'; Side='#1B2029'; Surface='#1F2530'; SurfaceAlt='#2A3140'; Border='#2C3443'; BorderStrong='#3D4656'
                            Text='#E9ECF1'; Muted='#8E97A6'; Accent='#4C9EEB'; OnAccent='#0B1220'; Hover='#252C38'; Selected='#2A3240'
                            TabOn='#E9ECF1'; TabOnText='#11151C'; LogBg='#12151B'; RowHover='#242B37'
                            OkFg='#4ADE80'; WarnFg='#FBBF24'; OffFg='#8E97A6'; WorkFg='#6CB6F5'; Badge='#2A3140' }
        light = [ordered]@{ Bg='#F3F4F7'; Side='#FFFFFF'; Surface='#FFFFFF'; SurfaceAlt='#E8EBF0'; Border='#E1E4EA'; BorderStrong='#C7CCD5'
                            Text='#1B1F27'; Muted='#68707D'; Accent='#0A6BC2'; OnAccent='#FFFFFF'; Hover='#EEF1F5'; Selected='#E6ECF5'
                            TabOn='#1B1F27'; TabOnText='#FFFFFF'; LogBg='#FFFFFF'; RowHover='#F3F6FA'
                            OkFg='#15803D'; WarnFg='#B45309'; OffFg='#68707D'; WorkFg='#0A6BC2'; Badge='#EEF1F5' }
    }
    $themeReg = 'HKCU:\Software\VeiloApps'
    function Set-Theme([string]$name) {
        if (-not $themes.ContainsKey($name)) { $name = 'dark' }
        $script:themeName = $name
        foreach ($k in $themes[$name].Keys) {
            [Windows.Media.SolidColorBrush]$br = New-Brush $themes[$name][$k]
            $win.Resources.Remove($k); $win.Resources.Add($k, $br.psobject.BaseObject)
        }
        $ThemeText.Text = if ($name -eq 'dark') { 'Light theme' } else { 'Dark theme' }
        $ThemeIcon.Text = if ($name -eq 'dark') { [string][char]0xE706 } else { [string][char]0xE708 }
        try { New-Item -Path $themeReg -Force -ErrorAction Stop | Out-Null; Set-ItemProperty -Path $themeReg -Name Theme2 -Value $name } catch {}
    }
    $savedTheme = (Get-ItemProperty $themeReg -ErrorAction SilentlyContinue).Theme2
    if (-not $savedTheme) { $savedTheme = (Get-ItemProperty 'HKCU:\Software\AppNest' -ErrorAction SilentlyContinue).Theme2 }
    if (-not $savedTheme) {
        $lightOs = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).AppsUseLightTheme
        $savedTheme = if ($lightOs -eq 1) { 'light' } else { 'dark' }
    }
    Set-Theme $savedTheme
    $BtnTheme.Add_Click({ Set-Theme $(if ($script:themeName -eq 'dark') { 'light' } else { 'dark' }) })

    # ---------- Pages ----------
    $pages = @{ NavInstall = $PageInstall; NavTools = $PageTools; NavLog = $PageLog; NavAbout = $PageAbout }
    foreach ($nv in @($NavInstall, $NavTools, $NavLog, $NavAbout)) {
        $nv.Add_Checked({
            foreach ($k in $pages.Keys) { $pages[$k].Visibility = if ($k -eq $this.Name) { 'Visible' } else { 'Collapsed' } }
            if ($this.Name -eq 'NavLog') { $LogBox.ScrollToEnd() }
        })
    }

    # ---------- App rows ----------
    function Get-Kind($a) {
        if ($a.id -or $a.ids) { 'WINGET' } elseif ($a.store) { 'STORE' } elseif ($a.script) { 'SCRIPT' } elseif ($a.web) { 'WEB' }
        elseif ($a.githubinstaller -or $a.github -or $a.zipsetup) { 'GITHUB' } elseif ($a.portable) { 'PORTABLE' } elseif ($a.page) { 'WEBSITE' } else { 'DIRECT' }
    }
    $rows = @{}
    $rowList = New-Object System.Collections.ArrayList
    foreach ($a in $apps) {
        $row = New-Object Windows.Controls.Border
        $row.BorderThickness = '0,0,0,1'; Use-Res $row $BRD 'Border'; $row.Background = [Windows.Media.Brushes]::Transparent
        $row.Padding = '18,0,18,0'; $row.MinHeight = 50; $row.Cursor = 'Hand'
        $g = New-Object Windows.Controls.Grid
        foreach ($w in 'Auto', '*', 'Auto', '84') {
            $cd = New-Object Windows.Controls.ColumnDefinition
            $cd.Width = if ($w -eq '*') { [Windows.GridLength]::new(1, 'Star') } elseif ($w -eq 'Auto') { [Windows.GridLength]::Auto } else { [Windows.GridLength]::new([double]$w) }
            $g.ColumnDefinitions.Add($cd)
        }
        $cb = New-Object Windows.Controls.CheckBox
        $cb.Style = $win.FindResource('Switch'); $cb.VerticalAlignment = 'Center'; $cb.Margin = '0,0,18,0'; $cb.IsChecked = [bool]$a.default
        [Windows.Controls.Grid]::SetColumn($cb, 0)

        $txt = New-Object Windows.Controls.StackPanel
        $txt.VerticalAlignment = 'Center'; $txt.Margin = '0,8,12,8'
        $nm = New-Object Windows.Controls.TextBlock
        $nm.Text = $a.name; $nm.FontSize = 13.5
        [void]$txt.Children.Add($nm)
        if ($a.desc) {
            $ds = New-Object Windows.Controls.TextBlock
            $ds.Text = $a.desc; $ds.FontSize = 11.5; $ds.TextTrimming = 'CharacterEllipsis'; $ds.Margin = '0,2,0,0'
            Use-Res $ds $FG 'Muted'
            [void]$txt.Children.Add($ds)
        }
        [Windows.Controls.Grid]::SetColumn($txt, 1)

        $st = New-Object Windows.Controls.TextBlock
        $st.Text = 'checking'; $st.FontSize = 12; $st.VerticalAlignment = 'Center'; $st.Margin = '0,0,16,0'
        Use-Res $st $FG 'WorkFg'
        [Windows.Controls.Grid]::SetColumn($st, 2)

        $badge = New-Object Windows.Controls.Border
        $badge.CornerRadius = '4'; $badge.Padding = '6,2'; $badge.HorizontalAlignment = 'Right'; $badge.VerticalAlignment = 'Center'
        Use-Res $badge $BG 'Badge'
        $bt = New-Object Windows.Controls.TextBlock
        $bt.Text = (Get-Kind $a); $bt.FontSize = 10; $bt.FontWeight = 'SemiBold'
        Use-Res $bt $FG 'Muted'
        $badge.Child = $bt
        [Windows.Controls.Grid]::SetColumn($badge, 3)

        foreach ($el in $cb, $txt, $st, $badge) { [void]$g.Children.Add($el) }
        $row.Child = $g
        $tip = "$($a.name)`n$($a.desc)`n`n" + $(if ($a.id) { "winget: $($a.id)" } elseif ($a.ids) { "winget: $($a.ids -join ', ')" } elseif ($a.githubinstaller) { "GitHub: $($a.githubinstaller)" } elseif ($a.zipsetup) { "GitHub: $($a.zipsetup)" } elseif ($a.store) { "Microsoft Store: $($a.store)" } elseif ($a.script) { "Official install script: $($a.script)" } elseif ($a.web) { $a.web } elseif ($a.portable) { $a.portable } else { $a.installer })
        $row.ToolTip = $tip.Trim()
        $row.Tag = $cb
        $row.Add_MouseEnter({ Use-Res $this $BG 'RowHover' })
        $row.Add_MouseLeave({ $this.Background = [Windows.Media.Brushes]::Transparent })
        $row.Add_MouseLeftButtonUp({ $this.Tag.IsChecked = -not $this.Tag.IsChecked; Update-Counts })   # the switch itself handles its own click
        $cb.Add_Click({ Update-Counts })

        [void]$AppList.Children.Add($row)
        $key = if ($a.id) { $a.id } else { "direct:$($a.name)" }
        $rows[$key] = @{ Check = $cb; Status = $st; Row = $row; App = $a }
        [void]$rowList.Add($rows[$key])
    }

    # ---------- Category tabs + search filter ----------
    $script:currentCat = '*'
    $categories = @($apps | ForEach-Object { $_.category } | Select-Object -Unique)
    function Add-Tab([string]$label, [string]$cat) {
        $rb = New-Object Windows.Controls.RadioButton
        $rb.GroupName = 'cats'; $rb.Style = $win.FindResource('Tab'); $rb.Content = $label; $rb.Tag = $cat
        $rb.Add_Checked({ $script:currentCat = $this.Tag; Update-Filter })
        [void]$TabBar.Children.Add($rb)
        $rb
    }
    $tabAll = Add-Tab 'All' '*'
    foreach ($c in $categories) { [void](Add-Tab $c $c) }
    $TabScroll.Add_PreviewMouseWheel({ param($s, $e) $TabScroll.ScrollToHorizontalOffset($TabScroll.HorizontalOffset - $e.Delta); $e.Handled = $true })

    function Get-Visible { @($rowList | Where-Object { $_.Row.Visibility -eq 'Visible' }) }
    function Update-Filter {
        $q = $SearchBox.Text.Trim().ToLower()
        foreach ($r in $rowList) {
            $a = $r.App
            $inCat = ($script:currentCat -eq '*') -or ($a.category -eq $script:currentCat)
            $hit = (-not $q) -or "$($a.name) $($a.category) $($a.id) $($a.desc)".ToLower().Contains($q)
            $r.Row.Visibility = if ($inCat -and $hit) { 'Visible' } else { 'Collapsed' }
        }
        $ListTitle.Text = if ($q) { 'Search results' } elseif ($script:currentCat -eq '*') { 'All apps' } else { $script:currentCat }
        $ListScroll.ScrollToTop()
        Update-Counts
    }
    function Update-Counts {
        $vis = Get-Visible
        $selVis = @($vis | Where-Object { $_.Check.IsChecked }).Count
        $ListCount.Text = "$selVis of $($vis.Count)"
        $sel = @($rowList | Where-Object { $_.Check.IsChecked }).Count
        $inst = @($rowList | Where-Object { $_.Status.Text -in 'Installed', 'Update available', 'Partly installed' }).Count
        $upd = @($rowList | Where-Object { $_.Status.Text -eq 'Update available' }).Count
        $SubTitle.Text = "$sel of $($rowList.Count) apps selected  |  $inst installed" + $(if ($upd) { "  |  $upd update" + $(if ($upd -gt 1) { 's' } else { '' }) } else { '' })
        $BtnInstall.Content = if ($sel) { "Install $sel selected" } else { 'Install selected' }
        foreach ($t in $TabBar.Children) {
            if ($t.Tag -eq '*') { continue }
            $n = @($rowList | Where-Object { $_.App.category -eq $t.Tag -and $_.Check.IsChecked }).Count
            $t.Content = if ($n) { "$($t.Tag)  $n" } else { $t.Tag }
        }
    }
    $SearchBox.Add_TextChanged({ $SearchHint.Visibility = if ($SearchBox.Text) { 'Collapsed' } else { 'Visible' }; Update-Filter })
    $SearchBox.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $SearchBox.Text = '' } })
    $BtnAll.Add_Click({  foreach ($r in (Get-Visible)) { $r.Check.IsChecked = $true };  Update-Counts })
    $BtnNone.Add_Click({ foreach ($r in (Get-Visible)) { $r.Check.IsChecked = $false }; Update-Counts })
    $tabAll.IsChecked = $true

    # ---------- Windows tools page ----------
    function Add-Tool([string]$glyph, [string]$title, [string]$desc, [string]$btnText, [scriptblock]$onClick, [bool]$danger = $false) {
        $row = New-Object Windows.Controls.Border
        $row.BorderThickness = '0,0,0,1'; Use-Res $row $BRD 'Border'; $row.Padding = '18,14'
        $dp = New-Object Windows.Controls.DockPanel
        $b = New-Object Windows.Controls.Button
        $b.Content = $btnText; $b.VerticalAlignment = 'Center'
        if ($danger) { $b.Foreground = New-Brush '#F87171' }
        $b.Add_Click($onClick)
        [Windows.Controls.DockPanel]::SetDock($b, 'Right')
        $ic = New-Object Windows.Controls.TextBlock
        $ic.Text = [string][char][Convert]::ToInt32($glyph, 16); $ic.FontFamily = $win.FindResource('Icons'); $ic.FontSize = 18
        $ic.Width = 36; $ic.VerticalAlignment = 'Center'; Use-Res $ic $FG 'Accent'
        $sp = New-Object Windows.Controls.StackPanel
        $sp.VerticalAlignment = 'Center'; $sp.Margin = '0,0,16,0'
        $t1 = New-Object Windows.Controls.TextBlock; $t1.Text = $title; $t1.FontSize = 13.5
        $t2 = New-Object Windows.Controls.TextBlock; $t2.Text = $desc; $t2.FontSize = 12; $t2.TextWrapping = 'Wrap'; $t2.Margin = '0,2,0,0'; Use-Res $t2 $FG 'Muted'
        [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2)
        [void]$dp.Children.Add($b); [void]$dp.Children.Add($ic); [void]$dp.Children.Add($sp)
        $row.Child = $dp
        [void]$ToolList.Children.Add($row)
        [void]$buttons.Add($b)
    }
    Add-Tool 'E81C' 'Create restore point' 'Saves a System Restore point so you can roll back driver or app changes.' 'Create' { Start-Work @([pscustomobject]@{ Action = 'restore' }) }
    Add-Tool 'E756' 'Allow PowerShell scripts' 'Lets your own .ps1 scripts run (RemoteSigned for this user); downloaded scripts still need a signature.' 'Allow' { Start-Work @([pscustomobject]@{ Action = 'execpolicy' }) }
    Add-Tool 'E8AF' 'Classic RDP warning' 'Brings back the short warning when opening .rdp files (RedirectionWarningDialogVersion = 1).' 'Apply' { Start-Work @([pscustomobject]@{ Action = 'rdpwarn' }) }
    Add-Tool 'E8A7' 'Desktop shortcut' 'Adds a Veilo Apps shortcut to the desktop and Start menu that opens it with admin rights, without a UAC prompt.' 'Create' { Start-Work @([pscustomobject]@{ Action = 'shortcut'; Announce = $true }) }
    Add-Tool 'E711' 'Remove Microsoft Edge' 'Uninstalls Edge. WebView2 stays, because other apps need it.' 'Remove' {
        if (Confirm-Action "Remove Microsoft Edge?`n`nWebView2 stays installed because other apps need it.") { Start-Work @([pscustomobject]@{ Action = 'edge' }) }
    } $true

    # ---------- Background worker (keeps the window responsive) ----------
    $sync = [hashtable]::Synchronized(@{
        Log      = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        Status   = [hashtable]::Synchronized(@{})
        Busy     = $false
        Progress = ''
        StatusBusy = $false
        StatusProgress = ''
        SPS      = $null
        SJob     = $null
        PS       = $null
        Job      = $null
        Winget   = $wingetExe
        RepoRaw  = $RepoRaw
        ScriptUrl = $ScriptUrl
    })

    $Worker = {
        param($sync, $tasks, $mode)
        $progKey = if ($mode -eq 'status') { 'StatusProgress' } else { 'Progress' }

        function Log([string]$m) { $sync.Log.Enqueue(('[{0:HH:mm:ss}] {1}' -f (Get-Date), $m)) }

        $barChars = '[{0}{1}]' -f [char]0x2588, [char]0x2592
        function Invoke-Winget([string[]]$WgArgs, [switch]$Quiet) {
            $clean = New-Object System.Collections.ArrayList
            $global:LASTEXITCODE = $null
            if (-not $Quiet) { Log "    > winget $($WgArgs -join ' ')" }
            try {
                & $sync.Winget @WgArgs 2>&1 | ForEach-Object {
                    $ln = ("$_" -split "`r")[-1].Trim()
                    if ($ln -and $ln -notmatch '^[\-\\|/ ]+$' -and $ln -notmatch $barChars) {
                        [void]$clean.Add($ln)
                        if (-not $Quiet) { $sync.Log.Enqueue("             $ln") }   # live output, like a console
                    }
                }
                $code = $LASTEXITCODE
            } catch {
                [void]$clean.Add("winget failed to run: $($_.Exception.Message)")
                $code = -1
            }
            if ($null -eq $code) { $code = -1 }
            [pscustomobject]@{ Code = $code; Lines = @($clean); Text = (@($clean) -join "`n") }
        }

        $ProgressPreference = 'SilentlyContinue'   # makes downloads much faster in Windows PowerShell

        # Apps that aren't in winget are found through Windows' list of installed programs
        function Find-Uninstall([string]$name) {
            if (-not $name) { return $null }
            $paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
            Get-ItemProperty $paths -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -like "*$name*" } | Select-Object -First 1
        }

        function Get-State($t) {
            if ($t.Portable) {
                if (Get-PortableExe $t) { return 'Installed' } else { return 'Not installed' }
            }
            if ($t.Store) {
                $has = if ($t.Appx) { Get-AppxPackage -Name $t.Appx -ErrorAction SilentlyContinue } else { Find-Uninstall $t.Detect }
                if ($has) { return 'Installed' } else { return 'Not installed' }
            }
            if ($t.Script -or $t.ZipSetup) {
                if (Find-ScriptApp $t) { return 'Installed' } else { return 'Not installed' }
            }
            if ($t.Web) {
                if (Test-Path (Get-WebLinks $t)[0]) { return 'Installed' } else { return 'Not installed' }
            }
            if (-not $t.Id) {
                if (Find-Uninstall $t.Detect) { return 'Installed' } else { return 'Not installed' }
            }
            $r = Invoke-Winget @('list', '--id', $t.Id, '-e', '--source', 'winget', '--accept-source-agreements') -Quiet
            if ($r.Code -ne 0) { return 'Not installed' }
            $idRx = [regex]::Escape($t.Id)
            $line = $r.Lines | Where-Object { $_ -match "(^|\s)$idRx(\s|$)" } | Select-Object -First 1
            if (-not $line) { return 'Not installed' }
            # after the ID come: installed version [, available version], source
            $after = $line.Substring($line.IndexOf($t.Id) + $t.Id.Length)
            if (([regex]::Matches($after, '\d+(\.\d+)+')).Count -ge 2) { return 'Update available' }
            'Installed'
        }

        # Download a vendor's installer, refuse it unless it carries a valid digital signature, then run it
        function Install-Direct($t) {
            $src = $t.Installer
            $fromGitHub = ($src -like 'github:*') -or ($src -match '^https://github\.com/[^/]+/[^/]+/releases/download/')
            if ($fromGitHub) {
                $src = Get-GitHubAsset $src.Substring(7) $t.Asset $t.Name
                if (-not $src) { return }
            }
            $fname = [IO.Path]::GetFileName(([uri]$src).AbsolutePath)
            if ([IO.Path]::GetExtension($fname) -notin '.exe', '.msi') { $fname = ($t.Name -replace '[^\w]', '') + '-setup.exe' }
            $file = Join-Path $env:TEMP $fname
            Log "Downloading $($t.Name)..."
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $ok = $false
            foreach ($u in @($src) + @($t.Mirrors | Where-Object { $_ })) {
                try {
                    Invoke-WebRequest -Uri $u -OutFile $file -UseBasicParsing -ErrorAction Stop
                    $ok = $true; break
                } catch { Log "$($t.Name): download failed from $(([uri]$u).Host): $($_.Exception.Message)" }
            }
            if (-not $ok) {
                if ($t.Url) {
                    Log "$($t.Name): opening its official page instead - download and run it there, then press Refresh."
                    Start-Process $t.Url
                }
                return
            }
            $sig = Get-AuthenticodeSignature $file
            if ($sig.Status -eq 'Valid') {
                $signer = $sig.SignerCertificate.Subject -replace '^CN="?([^,"]+).*', '$1'
            } elseif ($fromGitHub -and $sig.Status -eq 'NotSigned') {
                $signer = 'nobody (not code-signed; downloaded from the project''s official GitHub release)'
            } else {
                Log "$($t.Name): the installer is not validly signed ($($sig.Status)), so it was not run."
                Remove-Item $file -Force -ErrorAction SilentlyContinue
                return
            }
            if ([IO.Path]::GetExtension($file) -eq '.msi') {
                Log "$($t.Name): signed by $signer. Installing silently (MSI)..."
                Start-Process -FilePath msiexec.exe -ArgumentList "/i `"$file`" /qn /norestart ALLUSERS=1" -Wait
            } elseif ($t.Args) {
                Log "$($t.Name): signed by $signer. Installing silently..."
                Start-Process -FilePath $file -ArgumentList $t.Args -Wait
            } else {
                Log "$($t.Name): signed by $signer. Running the installer - finish its setup window."
                Start-Process -FilePath $file -Wait
            }
            Remove-Item $file -Force -ErrorAction SilentlyContinue
            if (Find-Uninstall $t.Detect) { Log "$($t.Name): installed." } else { Log "$($t.Name): setup closed, but it doesn't show as installed." }
        }

        # Portable apps: a single .exe kept in Program Files, with Start menu and desktop shortcuts
        function Get-PortableDir($t) { Join-Path $env:ProgramFiles ($t.Name -replace '[^\w\- ]', '') }
        function Get-PortableLinks($t) {
            @((Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$($t.Name).lnk"),
              (Join-Path $env:PUBLIC "Desktop\$($t.Name).lnk"))
        }
        function Stop-Portable($t) {
            Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($t.Exe)) -ErrorAction SilentlyContinue | Stop-Process -Force
            Start-Sleep -Milliseconds 500
        }

        # Apps whose maker ships an official PowerShell install script (per-user tools such as CLIs)
        function Update-PathFromRegistry {
            $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        }
        function Find-ScriptApp($t) {
            foreach ($p in @($t.DetectPath | Where-Object { $_ })) {
                $x = [Environment]::ExpandEnvironmentVariables($p)
                if (Test-Path $x) { return $x }
            }
            if ($t.DetectCmd) {
                Update-PathFromRegistry
                $c = Get-Command $t.DetectCmd -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($c) { return $c.Source }
            }
            $null
        }
        function Invoke-VendorScript($t, [string]$url, [string]$what) {
            # Per-user tools (CLIs) are installed the way you would by hand: as your normal Windows user, not as
            # administrator, in their own window that stays open so you can read the result.
            $id      = [guid]::NewGuid().ToString('N')
            $wrapper = Join-Path $env:TEMP "veiloapps-$id.ps1"
            $done    = Join-Path $env:TEMP "veiloapps-$id.done"
            $args2   = if ($t.Args) { " $($t.Args)" } else { '' }
            $title   = "$($t.Name) - official $what script"
            @"
`$Host.UI.RawUI.WindowTitle = '$($title -replace "'", "''")'
Write-Host 'Veilo Apps is running the official $what script for $($t.Name -replace "'", "''"):' -ForegroundColor Cyan
Write-Host '$url' -ForegroundColor DarkGray
Write-Host ''
& powershell.exe -NoProfile -Command "& ([scriptblock]::Create((Invoke-RestMethod '$url')))$args2"
`$code = `$LASTEXITCODE
Set-Content -Path '$done' -Value "`$code"
Write-Host ''
if (`$code -eq 0) { Write-Host 'Finished.' -ForegroundColor Green } else { Write-Host "The script ended with exit code `$code - see the messages above." -ForegroundColor Yellow }
Read-Host 'Press Enter to close this window'
"@ | Set-Content -Path $wrapper -Encoding UTF8

            $cmd = Join-Path $env:TEMP "veiloapps-$id.cmd"
            "@powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$wrapper`"" | Set-Content -Path $cmd -Encoding ASCII
            if ($t.AsAdmin) {
                Start-Process -FilePath cmd.exe -ArgumentList "/c `"$cmd`""
            } else {
                # explorer.exe starts it as the signed-in user without admin rights
                Start-Process -FilePath "$env:WINDIR\explorer.exe" -ArgumentList "`"$cmd`""
            }
            Log "$($t.Name): the official $what script is running in its own window (as $(if ($t.AsAdmin) { 'administrator' } else { 'your normal user' })). Answer its questions there; Veilo Apps waits for it."
            $waited = 0
            while (-not (Test-Path $done) -and $waited -lt 7200) { Start-Sleep -Seconds 2; $waited += 2 }
            $code = if (Test-Path $done) { (Get-Content $done -Raw).Trim() } else { 'timeout' }
            Remove-Item $wrapper, $done, $cmd -Force -ErrorAction SilentlyContinue
            if ($code -ne '0') { Log "$($t.Name): the script ended with exit code $code. Its window shows the details." }
        }

        function Install-Script($t) {
            Invoke-VendorScript $t $t.Script 'install'
            if (Find-ScriptApp $t) { Log "$($t.Name): installed." } else { Log "$($t.Name): the script finished, but $($t.Name) wasn't found. Check its window for errors." }
        }
        function Uninstall-Script($t) {
            $where = Find-ScriptApp $t
            if (-not $where) { Log "$($t.Name): not installed."; return }
            if ($t.UninstallScript) {
                Invoke-VendorScript $t $t.UninstallScript 'uninstall'
                if (Find-ScriptApp $t) { Log "$($t.Name): still installed - check its window." } else { Log "$($t.Name): removed." }
            } else {
                Log "$($t.Name): its maker doesn't provide an uninstaller. It's installed at $where - delete that file to remove it."
            }
        }

        # Apps shipped as a zip with their own setup program (latest GitHub release): extract it and open
        # the setup as your normal user, the way you would by hand. The same setup handles update and uninstall.
        function Open-ZipSetup($t, [string]$what) {
            $url = Get-GitHubAsset $t.ZipSetup $t.Asset $t.Name
            if (-not $url) { return }
            $dir = Join-Path $env:LOCALAPPDATA ("VeiloApps\" + ($t.Name -replace '[^\w\- ]', ''))
            $zip = Join-Path $env:TEMP (($t.Name -replace '[^\w]', '') + '.zip')
            Log "Downloading $($t.Name)..."
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing -ErrorAction Stop
                if (Test-Path $dir) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
                Expand-Archive -Path $zip -DestinationPath $dir -Force -ErrorAction Stop
            } catch { Log "$($t.Name): download or extract failed: $($_.Exception.Message)"; return }
            finally { Remove-Item $zip -Force -ErrorAction SilentlyContinue }
            $exe = Get-ChildItem $dir -Recurse -Filter $t.Run -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $exe) { Log "$($t.Name): $($t.Run) wasn't found in the download."; return }
            Get-ChildItem $dir -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
            $sig = Get-AuthenticodeSignature $exe.FullName
            if ($sig.Status -eq 'Valid') {
                $who = $sig.SignerCertificate.Subject -replace '^CN="?([^,"]+).*', '$1'
                Log "$($t.Name): signed by $who."
            } else { Log "$($t.Name): not code-signed; downloaded from the project's official GitHub release." }
            Log "$($t.Name): opening $($t.Run) as your normal user - $what in its window. Veilo Apps waits until you close it."
            Start-Process -FilePath "$env:WINDIR\explorer.exe" -ArgumentList "`"$($exe.FullName)`""
            $pn = [IO.Path]::GetFileNameWithoutExtension($t.Run)
            $w = 0
            while (-not (Get-Process -Name $pn -ErrorAction SilentlyContinue) -and $w -lt 60) { Start-Sleep -Seconds 1; $w++ }
            while ((Get-Process -Name $pn -ErrorAction SilentlyContinue) -and $w -lt 7200) { Start-Sleep -Seconds 2; $w += 2 }
            if (Find-ScriptApp $t) { Log "$($t.Name): installed." } else { Log "$($t.Name): not installed." }
        }

        # Microsoft Store apps (through winget's msstore source)
        function Install-Store($t) {
            Log "Installing $($t.Name) from the Microsoft Store..."
            $r = Invoke-Winget @('install', '--id', $t.Store, '--source', 'msstore', '--accept-package-agreements', '--accept-source-agreements')
            $has = if ($t.Appx) { Get-AppxPackage -Name $t.Appx -ErrorAction SilentlyContinue } else { Find-Uninstall $t.Detect }
            if ($r.Code -eq 0 -or $has) { Log "$($t.Name): installed." ; return }
            Log-Failure $t.Name $r
            if ($t.Installer) {
                Log "$($t.Name): trying the maker's own installer instead..."
                Install-Direct $t
                return
            }
            Log "$($t.Name): opening it in the Microsoft Store instead - click Get there."
            Start-Process "ms-windows-store://pdp/?ProductId=$($t.Store)"
        }
        function Uninstall-Store($t) {
            if (-not $t.Appx) { Uninstall-Direct $t; return }
            $pk = Get-AppxPackage -Name $t.Appx -ErrorAction SilentlyContinue
            if (-not $pk) { Log "$($t.Name): not installed."; return }
            Log "Uninstalling $($t.Name)..."
            try { $pk | Remove-AppxPackage -ErrorAction Stop; Log "$($t.Name): removed." }
            catch { Log "$($t.Name): couldn't remove it: $($_.Exception.Message)" }
        }

        # Websites as apps: Start menu and desktop shortcuts that open the site in your default browser
        function Get-WebLinks($t) {
            @((Join-Path ([Environment]::GetFolderPath('Programs')) "$($t.Name).url"),
              (Join-Path ([Environment]::GetFolderPath('Desktop'))  "$($t.Name).url"))
        }
        function Install-Web($t) {
            foreach ($lp in (Get-WebLinks $t)) { Set-Content -Path $lp -Value "[InternetShortcut]`r`nURL=$($t.Web)`r`n" -Encoding ASCII }
            Log "$($t.Name): added Start menu and desktop shortcuts to $($t.Web) (it has no Windows app; it opens in your browser)."
        }
        function Uninstall-Web($t) {
            Get-WebLinks $t | Where-Object { Test-Path $_ } | Remove-Item -Force -ErrorAction SilentlyContinue
            Log "$($t.Name): shortcuts removed."
        }

        # Newest GitHub release (pre-releases included) with a file matching the pattern
        function Get-GitHubAsset([string]$repo, [string]$pattern, [string]$name) {
            Log "Looking up the latest $name release on GitHub ($repo)..."
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            try {
                $rels = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases?per_page=15" -Headers @{ 'User-Agent' = 'VeiloApps' } -UseBasicParsing -ErrorAction Stop
            } catch { Log "$($name): couldn't reach GitHub: $($_.Exception.Message)"; return $null }
            $asset = @($rels) | Where-Object { -not $_.draft } | ForEach-Object { $_.assets } | Where-Object { $_.name -match $pattern } | Select-Object -First 1
            if (-not $asset) { Log "$($name): no Windows download found in the latest releases."; return $null }
            Log "$($name): found $($asset.name)"
            $asset.browser_download_url
        }

        # The app's .exe inside its folder (zip apps may keep it in a subfolder)
        function Get-PortableExe($t) {
            $dir = Get-PortableDir $t
            if (-not (Test-Path $dir)) { return $null }
            $direct = Join-Path $dir $t.Exe
            if (Test-Path $direct) { return $direct }
            $f = Get-ChildItem $dir -Recurse -Filter $t.Exe -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($f) { $f.FullName } else { $null }
        }

        function Install-Portable($t) {
            $dir = Get-PortableDir $t
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $url = $t.Portable
            if ($url -like 'github:*') {
                $url = Get-GitHubAsset $url.Substring(7) $t.Asset $t.Name
                if (-not $url) { return }
            }
            $isZip = $url -match '\.zip($|\?)'
            $tmp = Join-Path $env:TEMP $(if ($isZip) { (($t.Name -replace '[^\w]', '') + '.zip') } else { $t.Exe })
            Log "Downloading $($t.Name)..."
            try {
                Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -ErrorAction Stop
            } catch { Log "$($t.Name): download failed: $($_.Exception.Message)"; return }

            if ($isZip) {
                Log "$($t.Name): zip from the project's official release page; extracting..."
                Stop-Portable $t
                if (Test-Path $dir) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                try { Expand-Archive -Path $tmp -DestinationPath $dir -Force -ErrorAction Stop }
                catch { Log "$($t.Name): couldn't extract: $($_.Exception.Message)"; return }
                finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
            } else {
                $sig = Get-AuthenticodeSignature $tmp
                if ($sig.Status -eq 'Valid') {
                    $signer = $sig.SignerCertificate.Subject -replace '^CN="?([^,"]+).*', '$1'
                    Log "$($t.Name): signed by $signer."
                } elseif ($sig.Status -eq 'NotSigned') {
                    Log "$($t.Name): not digitally signed (normal for this portable build); using the official download link."
                } else {
                    Log "$($t.Name): the file's signature is broken ($($sig.Status)), so it was not installed."
                    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
                    return
                }
                Stop-Portable $t
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                Move-Item $tmp (Join-Path $dir $t.Exe) -Force
            }

            $exe = Get-PortableExe $t
            if (-not $exe) { Log "$($t.Name): $($t.Exe) wasn't found after installing."; return }
            $shell = New-Object -ComObject WScript.Shell
            foreach ($lnkPath in (Get-PortableLinks $t)) {
                $lnk = $shell.CreateShortcut($lnkPath)
                $lnk.TargetPath = $exe
                $lnk.WorkingDirectory = Split-Path $exe
                $lnk.Save()
            }
            Log "$($t.Name): installed to $dir, with Start menu and desktop shortcuts."
        }

        function Uninstall-Portable($t) {
            $dir = Get-PortableDir $t
            if (-not (Test-Path $dir)) { Log "$($t.Name): not installed."; return }
            Log "Uninstalling $($t.Name)..."
            Stop-Portable $t
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
            Get-PortableLinks $t | Where-Object { Test-Path $_ } | Remove-Item -Force -ErrorAction SilentlyContinue
            if (Test-Path $dir) { Log "$($t.Name): some files are in use; close it and try again." } else { Log "$($t.Name): removed." }
        }

        function Invoke-Uninstaller($u, [string]$extraArgs) {
            if ($u.QuietUninstallString) { $cmd = $u.QuietUninstallString }
            elseif ($u.UninstallString -match 'msiexec') {
                $guid = [regex]::Match($u.UninstallString, '\{[0-9A-Fa-f\-]+\}').Value
                $cmd = "msiexec.exe /x $guid /qb /norestart"
            } else {
                $cmd = $u.UninstallString
                if ($extraArgs) { $cmd = "$cmd $extraArgs" }
            }
            Log "    running: $cmd"
            Start-Process -FilePath cmd.exe -ArgumentList "/c `"$cmd`"" -Wait
        }

        function Uninstall-Direct($t) {
            $u = Find-Uninstall $t.Detect
            if (-not $u) { Log "$($t.Name): not installed."; return }
            Log "Uninstalling $($t.Name)..."
            Invoke-Uninstaller $u $t.UninstallArgs
            if (Find-Uninstall $t.Detect) { Log "$($t.Name): still installed - finish or check its uninstall window." } else { Log "$($t.Name): removed." }
        }

        # winget first; if winget can't, use the app's own uninstaller from Windows' program list
        function Uninstall-Winget($t) {
            Log "Uninstalling $($t.Name)..."
            $r = Invoke-Winget @('uninstall', '--id', $t.Id, '-e', '--silent', '--accept-source-agreements')
            if ($r.Code -eq 0) { Log "$($t.Name): removed."; return }
            if ($r.Code -eq $USER_SCOPE) {
                Log "$($t.Name): it was installed for your Windows user only, so winget won't remove it as admin. Using its own uninstaller instead..."
            } elseif ($r.Code -ne $NOT_FOUND) {
                Log-Failure $t.Name $r
                Log "$($t.Name): trying again with its normal uninstall window..."
                $r2 = Invoke-Winget @('uninstall', '--id', $t.Id, '-e', '--accept-source-agreements')
                if ($r2.Code -eq 0) { Log "$($t.Name): removed."; return }
            }
            # Look it up in Windows' program list: the name winget reported first ("Found Chromium [...]"), then ours
            $names = New-Object System.Collections.ArrayList
            foreach ($ln in $r.Lines) { if ($ln -match '^Found (.+?) \[') { [void]$names.Add($Matches[1].Trim()) } }
            [void]$names.Add($t.Detect); [void]$names.Add($t.Name)
            $u = $null
            foreach ($nm in ($names | Where-Object { $_ } | Select-Object -Unique)) { $u = Find-Uninstall $nm; if ($u) { break } }
            if (-not $u) { Log "$($t.Name): winget and Windows' program list don't show it as installed."; return }
            Log "$($t.Name): using its own uninstaller ($($u.DisplayName))..."
            Invoke-Uninstaller $u ''
            Start-Sleep -Seconds 2
            if (Find-Uninstall $u.DisplayName) { Log "$($t.Name): still installed - finish or check its uninstall window." } else { Log "$($t.Name): removed." }
        }

        function Log-Failure($name, $r) { Log ('{0}: failed (code 0x{1:X8}).' -f $name, $r.Code) }

        $UP_TO_DATE  = -1978335189   # 0x8A15002B no applicable update
        $NOT_FOUND   = -1978335212   # 0x8A150014 no installed package found
        $ALREADY     = -1978335135   # 0x8A150061 already installed
        $USER_SCOPE  = -1978335107   # 0x8A15007D installed for one user; winget won't touch it from an admin session

        try {
            $i = 0; $n = @($tasks).Count
            foreach ($t in $tasks) {
                $i++
                $sync[$progKey] = "($i of $n)"

                # A card that covers several winget packages (e.g. Visual C++ x64 + x86)
                if (@($t.Ids | Where-Object { $_ }).Count) {
                    $verb = @{ install = 'install'; update = 'upgrade'; uninstall = 'uninstall' }[$t.Action]
                    if ($verb) {
                        $sync.Status[$t.Key] = @{ install = 'Installing...'; upgrade = 'Updating...'; uninstall = 'Removing...' }[$verb]
                        Log "$($t.Name): $verb..."
                        foreach ($gid in $t.Ids) {
                            $wa = @($verb, '--id', $gid, '-e', '--silent', '--accept-source-agreements')
                            if ($verb -ne 'uninstall') { $wa += @('--source', 'winget') }
                            if ($verb -ne 'uninstall') { $wa += '--accept-package-agreements' }
                            $r = Invoke-Winget $wa
                            if ($r.Code -eq 0)                           { Log "    $($gid): done." }
                            elseif ($r.Code -in $UP_TO_DATE, $ALREADY)  { Log "    $($gid): already up to date." }
                            elseif ($r.Code -eq $NOT_FOUND)             { Log "    $($gid): not installed." }
                            else                                         { Log-Failure "    $gid" $r }
                        }
                    }
                    $states = @(foreach ($gid in $t.Ids) { Get-State ([pscustomobject]@{ Id = $gid }) })
                    $missing = @($states | Where-Object { $_ -eq 'Not installed' }).Count
                    $sync.Status[$t.Key] = if ($missing -eq $states.Count) { 'Not installed' }
                                           elseif ($missing)                 { 'Partly installed' }
                                           elseif ($states -contains 'Update available') { 'Update available' }
                                           else                              { 'Installed' }
                    continue
                }

                switch ($t.Action) {

                    'migrate' {
                        # Older names of this tool: remove their task, shortcuts and folder (the Veilo Apps shortcut replaces them)
                        foreach ($old in @(@('AppNest', 'AppNest'), @('SoftservTools', 'Softserv Tools'), @('SoftServeTools', 'SoftServe Tools'), @('MyApps', 'My Apps'))) {
                            Unregister-ScheduledTask -TaskName "$($old[0])-$env:USERNAME" -Confirm:$false -ErrorAction SilentlyContinue
                            foreach ($folder in 'Programs', 'Desktop') {
                                Remove-Item (Join-Path ([Environment]::GetFolderPath($folder)) "$($old[1]).lnk") -Force -ErrorAction SilentlyContinue
                            }
                            Remove-Item (Join-Path $env:ProgramData $old[0]) -Recurse -Force -ErrorAction SilentlyContinue
                        }
                        Log 'AppNest is now Veilo Apps: the old shortcut was replaced by "Veilo Apps".'
                    }

                    'shortcut' {
                        # Keep a local copy in a folder only admins can change, and a task that runs it with admin rights.
                        # No hidden window, no download-and-run in the task: just a normal script file.
                        try {
                            $dir   = Join-Path $env:ProgramData 'VeiloApps'
                            $local = Join-Path $dir 'install.ps1'
                            $ico   = Join-Path $dir 'veilo-apps.ico'
                            New-Item -ItemType Directory -Path $dir -Force | Out-Null
                            & icacls.exe $dir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null

                            # Refresh the local copy (used from the next launch on)
                            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                            $tmp = "$local.new"
                            Invoke-WebRequest -Uri $sync.ScriptUrl -OutFile $tmp -UseBasicParsing -ErrorAction Stop
                            if ((Get-Item $tmp).Length -gt 20000 -and (Select-String -Path $tmp -Pattern 'function Start-MyApps' -Quiet)) {
                                Move-Item $tmp $local -Force
                            } else { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }

                            # The Veilo Apps icon for the shortcuts
                            try { Invoke-WebRequest -Uri "$($sync.RepoRaw)/veilo-apps.ico" -OutFile $ico -UseBasicParsing -ErrorAction Stop } catch {}

                            $tn  = "VeiloApps-$env:USERNAME"
                            $arg = "-NoProfile -ExecutionPolicy RemoteSigned -WindowStyle Minimized -File `"$local`""
                            $act = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $arg
                            $pri = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
                            $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
                            $old = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
                            $isNew = -not $old -or ($old.Actions[0].Arguments -ne $arg)
                            Register-ScheduledTask -TaskName $tn -Action $act -Principal $pri -Settings $set `
                                -Description 'Opens Veilo Apps (from C:\ProgramData\VeiloApps) with admin rights' -Force -ErrorAction Stop | Out-Null


                            $shell = New-Object -ComObject WScript.Shell
                            foreach ($lp in @((Join-Path ([Environment]::GetFolderPath('Programs')) 'Veilo Apps.lnk'),
                                              (Join-Path ([Environment]::GetFolderPath('Desktop'))  'Veilo Apps.lnk'))) {
                                $l = $shell.CreateShortcut($lp)
                                $l.TargetPath   = "$env:SystemRoot\System32\schtasks.exe"
                                $l.Arguments    = "/run /tn `"$tn`""
                                $l.IconLocation = if (Test-Path $ico) { "$ico,0" } else { "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe,0" }
                                $l.WindowStyle  = 7
                                $l.Description  = 'Veilo Apps installer'
                                $l.Save()
                            }
                            if ($isNew -or $t.Announce) { Log 'Shortcut ready: "Veilo Apps" on the desktop and in the Start menu (no UAC prompt).' }
                        } catch { Log "Couldn't set up the Veilo Apps shortcut: $($_.Exception.Message)" }
                    }

                    'wingetcheck' {
                        $r = Invoke-Winget @('--version') -Quiet
                        if ($r.Code -eq 0) { Log "winget $($r.Lines -join ' ')" }
                        else { Log "winget isn't working: $($r.Text)" }
                    }

                    'status' { $sync.Status[$t.Key] = Get-State $t }

                    'statusall' {
                        # Two winget calls for everything, instead of one per app
                        $items = @($t.Items)
                        $installed = $null
                        $tmp = Join-Path $env:TEMP ("sst-export-{0}.json" -f [guid]::NewGuid().ToString('N'))
                        $sync.StatusProgress = '(reading installed apps)'
                        $null = Invoke-Winget @('export', '-o', $tmp, '--source', 'winget', '--include-versions', '--accept-source-agreements') -Quiet
                        if (Test-Path $tmp) {
                            try {
                                $installed = @{}
                                foreach ($src in @((Get-Content $tmp -Raw | ConvertFrom-Json).Sources)) {
                                    foreach ($pk in @($src.Packages)) { $installed[("$($pk.PackageIdentifier)").ToLower()] = $true }
                                }
                            } catch { $installed = $null }
                            Remove-Item $tmp -Force -ErrorAction SilentlyContinue
                        }
                        $upLines = @()
                        if ($installed) {
                            $sync.StatusProgress = '(checking for updates)'
                            $upLines = (Invoke-Winget @('upgrade', '--source', 'winget', '--include-unknown', '--accept-source-agreements') -Quiet).Lines
                        }
                        function Get-FastState([string]$id) {
                            if (-not $installed.ContainsKey($id.ToLower())) { return 'Not installed' }
                            $rx = "(^|\s)$([regex]::Escape($id))(\s|$)"
                            if (@($upLines | Where-Object { $_ -match $rx }).Count) { 'Update available' } else { 'Installed' }
                        }
                        $j = 0
                        foreach ($x in $items) {
                            $j++; $sync.StatusProgress = "($j of $($items.Count))"
                            $gids = @($x.Ids | Where-Object { $_ })
                            if ($gids.Count) {
                                $states = @(foreach ($gid in $gids) { if ($installed) { Get-FastState $gid } else { Get-State ([pscustomobject]@{ Id = $gid }) } })
                                $missing = @($states | Where-Object { $_ -eq 'Not installed' }).Count
                                $sync.Status[$x.Key] = if ($missing -eq $states.Count) { 'Not installed' }
                                                       elseif ($missing) { 'Partly installed' }
                                                       elseif ($states -contains 'Update available') { 'Update available' }
                                                       else { 'Installed' }
                            }
                            elseif ($x.Id -and $installed) { $sync.Status[$x.Key] = Get-FastState $x.Id }
                            else { $sync.Status[$x.Key] = Get-State $x }
                        }
                    }

                    'install' {
                        $sync.Status[$t.Key] = 'Installing...'
                        if ($t.ZipSetup)  { Open-ZipSetup $t 'choose Install (or Update)'; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Script)    { Install-Script $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Store)     { Install-Store $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Web)       { Install-Web $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Portable)  { Install-Portable $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Page) {
                            Log "$($t.Name): its maker only offers the installer on their website. Opening $($t.Page) - download and run it, then press Refresh."
                            Start-Process $t.Page
                            $sync.Status[$t.Key] = Get-State $t; break
                        }
                        if ($t.Installer) { Install-Direct $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if (-not $t.Id) { Log "$($t.Name): this version of Veilo Apps doesn't know how to install it. Close and reopen Veilo Apps to get the latest version."; break }
                        Log "Installing $($t.Name)..."
                        $wa = @('install', '--id', $t.Id, '-e', '--source', 'winget', '--silent',
                                '--accept-package-agreements', '--accept-source-agreements')
                        if ($t.Scope)    { $wa += @('--scope', $t.Scope) }
                        if ($t.Override) { $wa += @('--override', $t.Override) }
                        $r = Invoke-Winget $wa
                        if ($r.Text -match 'hash does not match') {
                            Log "$($t.Name): the vendor's file no longer matches winget's checksum. Opening the official download page instead."
                            if ($t.Url) { Start-Process $t.Url }
                        }
                        elseif ($r.Code -eq 0) { Log "$($t.Name): installed." }
                        elseif ($r.Code -in $UP_TO_DATE, $ALREADY) { Log "$($t.Name): already installed and up to date." }
                        else { Log-Failure $t.Name $r }
                        $sync.Status[$t.Key] = Get-State $t
                    }

                    'update' {
                        $sync.Status[$t.Key] = 'Updating...'
                        if ($t.ZipSetup)  { Open-ZipSetup $t 'choose Install (or Update)'; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Script)    { Install-Script $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Store)     { Install-Store $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Web)       { Install-Web $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Portable)  { Install-Portable $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Page) {
                            Log "$($t.Name): its maker only offers the installer on their website. Opening $($t.Page) - download and run it, then press Refresh."
                            Start-Process $t.Page
                            $sync.Status[$t.Key] = Get-State $t; break
                        }
                        if ($t.Installer) { Install-Direct $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if (-not $t.Id) { Log "$($t.Name): this version of Veilo Apps doesn't know how to update it. Close and reopen Veilo Apps to get the latest version."; break }
                        Log "Updating $($t.Name)..."
                        $wa = @('upgrade', '--id', $t.Id, '-e', '--source', 'winget', '--silent',
                                '--accept-package-agreements', '--accept-source-agreements')
                        if ($t.Scope)    { $wa += @('--scope', $t.Scope) }
                        if ($t.Override) { $wa += @('--override', $t.Override) }
                        $r = Invoke-Winget $wa
                        if ($r.Text -match 'hash does not match') {
                            Log "$($t.Name): checksum mismatch. Opening the official download page instead."
                            if ($t.Url) { Start-Process $t.Url }
                        }
                        elseif ($r.Code -eq 0)          { Log "$($t.Name): updated." }
                        elseif ($r.Code -eq $UP_TO_DATE) { Log "$($t.Name): already up to date." }
                        elseif ($r.Code -eq $USER_SCOPE) { Log "$($t.Name): installed for your user only, so it can't be updated from here. It usually updates itself; or Uninstall and Install it again here to install it for all users." }
                        elseif ($r.Code -eq $NOT_FOUND)  { Log "$($t.Name): not installed, nothing to update." }
                        else { Log-Failure $t.Name $r }
                        $sync.Status[$t.Key] = Get-State $t
                    }

                    'uninstall' {
                        $sync.Status[$t.Key] = 'Removing...'
                        if ($t.ZipSetup)  { Open-ZipSetup $t 'choose Uninstall'; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Script)    { Uninstall-Script $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Store)     { Uninstall-Store $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Web)       { Uninstall-Web $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Portable)  { Uninstall-Portable $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if ($t.Installer -or $t.Page) { Uninstall-Direct $t; $sync.Status[$t.Key] = Get-State $t; break }
                        if (-not $t.Id) { Log "$($t.Name): this version of Veilo Apps doesn't know how to uninstall it. Close and reopen Veilo Apps to get the latest version."; break }
                        Uninstall-Winget $t
                        $sync.Status[$t.Key] = Get-State $t
                    }

                    'updateall' {
                        Log 'Updating every app winget knows about (this can take a while)...'
                        $r = Invoke-Winget @('upgrade', '--all', '--source', 'winget', '--silent',
                                             '--accept-package-agreements', '--accept-source-agreements')
                        $r.Lines | Where-Object { $_ -match 'Successfully|failed|Installing|No installed package|No available upgrade' } |
                            Select-Object -Last 15 | ForEach-Object { Log "    $_" }
                        Log 'Update everything: finished.'
                    }

                    'rdpwarn' {
                        try {
                            $k = 'HKLM:\Software\Policies\Microsoft\Windows NT\Terminal Services\Client'
                            New-Item -Path $k -Force | Out-Null
                            New-ItemProperty -Path $k -Name 'RedirectionWarningDialogVersion' -PropertyType DWord -Value 1 -Force | Out-Null
                            Log 'RDP: classic connection warning set (RedirectionWarningDialogVersion = 1). Applies to the next .rdp file you open.'
                        } catch { Log "RDP setting failed: $($_.Exception.Message)" }
                    }

                    'execpolicy' {
                        Log 'Allowing PowerShell scripts for this user (RemoteSigned)...'
                        try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser -Force -ErrorAction Stop } catch {}
                        $cu = Get-ExecutionPolicy -Scope CurrentUser
                        if ("$cu" -eq 'RemoteSigned') { Log 'Done: your own .ps1 scripts now run; downloaded ones must be signed.' }
                        else { Log "Could not change it (CurrentUser is $cu). A Group Policy may be controlling it." }
                        foreach ($gp in 'MachinePolicy', 'UserPolicy') {
                            $v = Get-ExecutionPolicy -Scope $gp
                            if ("$v" -ne 'Undefined') { Log "    Note: $gp is set to $v, which overrides this." }
                        }
                    }

                    'restore' {
                        Log 'Creating a restore point...'
                        try {
                            Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
                            $w = $null
                            Checkpoint-Computer -Description 'Veilo Apps' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningVariable w -WarningAction SilentlyContinue
                            if ($w) { Log "Restore point: $w" } else { Log 'Restore point created.' }
                        } catch { Log "Restore point failed: $($_.Exception.Message)" }
                    }

                    'edge' {
                        $exe = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
                        if (-not (Test-Path $exe)) { Log 'Microsoft Edge is not installed.'; break }
                        Log 'Removing Microsoft Edge (WebView2 is left alone)...'
                        Get-Process msedge -ErrorAction SilentlyContinue | Stop-Process -Force
                        $sys = "$env:SystemRoot\SystemApps\Microsoft.MicrosoftEdge_8wekyb3d8bbwe"
                        New-Item -ItemType Directory -Path $sys -Force | Out-Null
                        New-Item -ItemType File -Path "$sys\MicrosoftEdge.exe" -Force | Out-Null
                        $setup = Get-ChildItem "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\*\Installer\setup.exe" -ErrorAction SilentlyContinue |
                                 Select-Object -First 1
                        if (-not $setup) { Log 'Edge setup.exe not found.'; break }
                        & $setup.FullName --uninstall --system-level --verbose-logging --force-uninstall
                        for ($s = 0; $s -lt 90 -and (Test-Path $exe); $s += 3) { Start-Sleep -Seconds 3 }
                        if (Test-Path $exe) { Log 'Edge is still there. Check %TEMP%\msedge_installer.log for the reason.' }
                        else { Log 'Microsoft Edge removed.' }
                    }
                }
            }
        }
        catch { Log "Error: $($_.Exception.Message)" }
        finally {
            if ($mode -eq 'status') { $sync.StatusBusy = $false; $sync.StatusProgress = '' }
            else { $sync.Busy = $false; $sync.Progress = '' }
        }
    }

    function Start-Work($tasks) {
        if ($sync.Busy) { $LogBox.AppendText("Still working on the previous task - wait for it to finish.`r`n"); $LogBox.ScrollToEnd(); return }
        $tasks = @($tasks)
        if ($tasks.Count -eq 0) { $LogBox.AppendText("Nothing selected.`r`n"); return }
        $sync.Busy = $true
        $ps = [powershell]::Create()
        [void]$ps.AddScript($Worker).AddArgument($sync).AddArgument($tasks).AddArgument('work')
        $sync.PS  = $ps
        $sync.Job = $ps.BeginInvoke()
    }

    # Status checks run on their own, so the buttons stay usable while they run
    function Start-Status {
        if ($sync.StatusBusy) { return }
        $sync.StatusBusy = $true
        $ps = [powershell]::Create()
        $job = @([pscustomobject]@{ Action = 'statusall'; Items = @(Get-StatusTasks) })
        [void]$ps.AddScript($Worker).AddArgument($sync).AddArgument($job).AddArgument('status')
        $sync.SPS  = $ps
        $sync.SJob = $ps.BeginInvoke()
    }

    function Get-AppKey($app) { if ($app.id) { $app.id } else { "direct:$($app.name)" } }
    function New-Task($action, $app) {
        [pscustomobject]@{ Action = $action; Key = (Get-AppKey $app); Id = $app.id; Name = $app.name
                           Url = $app.homepage; Installer = $(if ($app.githubinstaller) { "github:$($app.githubinstaller)" } else { $app.installer }); Args = $app.args; UninstallArgs = $app.uninstallargs; Portable = $(if ($app.github) { "github:$($app.github)" } else { $app.portable }); Asset = $app.asset; Page = $app.page; Mirrors = @($app.mirrors); Store = $app.store; Script = $app.script; UninstallScript = $app.uninstallscript; DetectPath = @($app.detectpath); DetectCmd = $app.detectcmd; ZipSetup = $app.zipsetup; Run = $app.run; AsAdmin = [bool]$app.asadmin; Appx = $app.appx; Web = $app.web; Exe = $app.exe; Scope = $app.scope; Override = $app.override; Ids = @($app.ids | Where-Object { $_ }); Detect = $(if ($app.detect) { $app.detect } else { $app.name }) }
    }
    function Get-Selected { @($rows.Values | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.App }) }
    function Get-StatusTasks { @($apps | ForEach-Object { New-Task 'status' $_ }) }
    function Confirm-Action($text) {
        [Windows.MessageBox]::Show($win, $text, 'Veilo Apps', 'YesNo', 'Question') -eq 'Yes'
    }

    # ---------- UI refresh timer ----------
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $timer.Add_Tick({
        $m = $null; $added = $false
        while ($sync.Log.TryDequeue([ref]$m)) {
            $LogBox.AppendText("$m`r`n"); $added = $true
            if ($m -match 'winget v\d') { $AboutWinget.Text = ($m -replace '^\[[^\]]+\]\s*', '') }
            $script:lastLine = ($m -replace '^\[[^\]]+\]\s*', '').Trim()
        }
        if ($added) { $LogBox.ScrollToEnd() }

        $changed = $false
        foreach ($id in @($sync.Status.Keys)) {
            if (-not $rows.ContainsKey($id)) { continue }
            $s = $sync.Status[$id]; $lbl = $rows[$id].Status
            if ($lbl.Text -ne $s) {
                $lbl.Text = $s; $changed = $true
                $k = switch ($s) { 'Installed' { 'OkFg' } 'Update available' { 'WarnFg' } 'Partly installed' { 'WarnFg' } 'Not installed' { 'OffFg' } default { 'WorkFg' } }
                Use-Res $lbl $FG $k
            }
        }
        if ($changed) { Update-Counts }

        $busy = $sync.Busy; $sBusy = $sync.StatusBusy
        foreach ($b in $buttons) { $b.IsEnabled = -not $busy }
        $StatusText.Text = if ($busy) { "Working $($sync.Progress)  -  $($script:lastLine)" } elseif ($sBusy) { "Checking installed apps $($sync.StatusProgress)" } else { 'Ready' }
        $BusyBar.IsIndeterminate = ($busy -or $sBusy)
        if (-not ($busy -or $sBusy)) { $BusyBar.Value = 0 }
        if (-not $sBusy -and $sync.SPS) {
            try { $sync.SPS.EndInvoke($sync.SJob) | Out-Null } catch {}
            $sync.SPS.Dispose(); $sync.SPS = $null
        }
        if (-not $busy -and $sync.PS) {
            try { $sync.PS.EndInvoke($sync.Job) | Out-Null } catch {}
            $sync.PS.Dispose(); $sync.PS = $null
            Start-Status   # re-check everything after each action
        }
    })

    # ---------- Buttons ----------
    $BtnInstall.Add_Click({ Start-Work (Get-Selected | ForEach-Object { New-Task 'install' $_ }) })
    $BtnUpdate.Add_Click({  Start-Work (Get-Selected | ForEach-Object { New-Task 'update'  $_ }) })
    $BtnUninstall.Add_Click({
        $sel = @(Get-Selected)
        if ($sel.Count -and (Confirm-Action ("Uninstall these apps?`n`n" + (($sel | ForEach-Object { $_.name }) -join "`n")))) {
            Start-Work ($sel | ForEach-Object { New-Task 'uninstall' $_ })
        }
    })
    $BtnUpdateAll.Add_Click({ Start-Work @([pscustomobject]@{ Action = 'updateall' }) })
    $BtnRefresh.Add_Click({ Start-Status })
    $win.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'F5') { Start-Status } })

    $win.Add_Closing({
        param($sender, $e)
        if ($sync.Busy -and -not (Confirm-Action 'Still working. Close anyway?')) { $e.Cancel = $true }
    })
    $win.Add_Loaded({
        $LogBox.AppendText("Loaded $($apps.Count) apps. Checking what's installed...`r`n")
        Update-Counts
        $startup = @([pscustomobject]@{ Action = 'wingetcheck' })
        if ((Get-ScheduledTask -TaskName "AppNest-$env:USERNAME" -ErrorAction SilentlyContinue) -or (Get-ScheduledTask -TaskName "SoftservTools-$env:USERNAME" -ErrorAction SilentlyContinue)) {
            $startup += [pscustomobject]@{ Action = 'migrate' }, [pscustomobject]@{ Action = 'shortcut'; Announce = $true }
        } elseif (Get-ScheduledTask -TaskName "VeiloApps-$env:USERNAME" -ErrorAction SilentlyContinue) { $startup += [pscustomobject]@{ Action = 'shortcut' } }
        Start-Work $startup
        Start-Status
    })

    $timer.Start()
    [void]$win.ShowDialog()
    $timer.Stop()
}

Start-MyApps
