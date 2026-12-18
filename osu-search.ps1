# osu! beatmap browser: search the osu.direct mirror, filter by mode / status / stars, download into Songs.
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Net.Http, Microsoft.VisualBasic
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$settingsFile = Join-Path $PSScriptRoot 'settings.txt'   # holds the chosen Songs folder
$script:songs = $null; $script:osuExe = $null
$api    = 'https://osu.direct/api'
$PAGE   = 30
$STAR = [char]0x2605; $DOT = " $([char]0xB7) "; $ICON_PLAY = [string][char]0x25B6; $ICON_STOP = [string][char]0x25A0; $CHECK = [char]0x2713
$MODES = 'osu!', 'taiko', 'catch', 'mania'

$http = [Net.Http.HttpClient]::new()
$http.Timeout = [TimeSpan]::FromMinutes(10)
[void]$http.DefaultRequestHeaders.UserAgent.TryParseAdd('osu-dl-script/1.0')
$brushConv = [Windows.Media.BrushConverter]::new()
function B($hex) { $brushConv.ConvertFromString($hex) }

$installed = [Collections.Generic.HashSet[string]]::new()

# ---------- updates from GitHub (logic) ----------
# These run in a background runspace, so they only use each other and their parameters.
$UPDATE_API = 'https://api.github.com/repos/FirdausYudha/Osu-Beatmap-Browser'
$UPDATE_RAW = 'https://raw.githubusercontent.com/FirdausYudha/Osu-Beatmap-Browser'

function Get-Web($url) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $c = [Net.WebClient]::new(); $c.Headers.Add('User-Agent', 'osu-beatmap-browser')
    try { , $c.DownloadData($url) } finally { $c.Dispose() }
}

# git's own fingerprint of a file
function Get-BlobSha([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA1]::Create()
    try { ([BitConverter]::ToString($sha.ComputeHash([byte[]]([Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)") + [byte]0 + $bytes))) -replace '-').ToLower() } finally { $sha.Dispose() }
}

# CRLF <-> LF without touching any other byte (GitHub stores LF, Windows scripts use CRLF)
function Set-LineEnds([byte[]]$bytes, $eol) { $l1 = [Text.Encoding]::GetEncoding(28591); , $l1.GetBytes($l1.GetString($bytes).Replace("`r`n", "`n").Replace("`n", $eol)) }

function Test-SameFile($path, $sha) {
    if (-not [IO.File]::Exists($path)) { return $false }
    $b = [IO.File]::ReadAllBytes($path)
    (Get-BlobSha $b) -eq $sha -or (Get-BlobSha (Set-LineEnds $b "`n")) -eq $sha
}

# the newest commit on main and the app files that differ from it (tools/ and dotfiles aren't part of the app)
function Find-Update($dir, $api) {
    $c = [Text.Encoding]::UTF8.GetString((Get-Web "$api/commits/main")) | ConvertFrom-Json
    $tree = [Text.Encoding]::UTF8.GetString((Get-Web "$api/git/trees/$($c.sha)?recursive=1")) | ConvertFrom-Json
    $files = @(foreach ($f in $tree.tree) {
            if ($f.type -ne 'blob' -or $f.path -match '^(tools/|\.)|\.\.|[:\\]') { continue }
            if (-not (Test-SameFile (Join-Path $dir $f.path) $f.sha)) { @{ Path = $f.path; Sha = $f.sha } }
        })
    if (-not @($tree.tree | Where-Object { $_.path -eq 'osu-search.ps1' }).Count) { throw 'GitHub sent an unexpected file list.' }
    @{ Commit = $c.sha; Date = ([datetime]$c.commit.committer.date).ToLocalTime().ToString('d MMM yyyy', [Globalization.CultureInfo]::InvariantCulture); What = ("$($c.commit.message)" -split "`n")[0].Trim(); Files = $files }
}

# downloads and checks everything first, keeps the old files in backups, then swaps; any failure puts the old files back
function Install-Update($dir, $raw, $update, $sync) {
    $new = [ordered]@{}
    foreach ($f in @($update.Files | Sort-Object { $_.Path -eq 'osu-search.ps1' })) {   # the app itself last
        $b = Get-Web "$raw/$($update.Commit)/$([uri]::EscapeUriString($f.Path))"
        if ((Get-BlobSha $b) -ne $f.Sha) { throw "$($f.Path) arrived damaged. Nothing was changed." }
        if ($f.Path -match '\.(ps1|bat)$') { $b = Set-LineEnds $b "`r`n" }
        if ($f.Path -like '*.ps1') {
            $err = $null; $tok = $null; [void][Management.Automation.Language.Parser]::ParseInput([Text.Encoding]::UTF8.GetString($b), [ref]$tok, [ref]$err)
            if ($err) { throw "The new $($f.Path) has errors, so it was not installed." }
        }
        $new[$f.Path] = $b
    }
    $bk = Join-Path $dir "backups\before update $(Get-Date -Format 'yyyyMMdd-HHmmss')"; [void][IO.Directory]::CreateDirectory($bk)
    $done = [Collections.Generic.List[string]]::new()
    if ($sync) { $sync.Swapping = $true }
    try {
        foreach ($p in $new.Keys) {
            $to = Join-Path $dir $p; $old = Join-Path $bk $p
            if ([IO.File]::Exists($to)) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($old)); [IO.File]::Copy($to, $old, $true) }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to)); $done.Add($p); [IO.File]::WriteAllBytes($to, $new[$p])
        }
    } catch {
        $why = $_.Exception.GetBaseException().Message
        foreach ($p in $done) { $to = Join-Path $dir $p; $old = Join-Path $bk $p; try { if ([IO.File]::Exists($old)) { [IO.File]::Copy($old, $to, $true) } else { [IO.File]::Delete($to) } } catch {} }
        throw "Could not replace the files, so the old version is back. $why"
    } finally { if ($sync) { $sync.Swapping = $false } }
}

# settings.txt: line 1 = Songs folder (may be empty), then 'auto-update: off' if you turned it off
function Test-AutoUpdate { -not ([IO.File]::Exists($settingsFile) -and @([IO.File]::ReadAllLines($settingsFile)) -contains 'auto-update: off') }
function Save-Settings($folder, [bool]$auto) { [IO.File]::WriteAllLines($settingsFile, [string[]]@(@("$folder") + @(if (-not $auto) { 'auto-update: off' })), [Text.UTF8Encoding]::new($true)) }
function Set-AutoUpdate([bool]$on) {
    $folder = if ([IO.File]::Exists($settingsFile)) { @([IO.File]::ReadAllLines($settingsFile))[0] }
    if ($folder -eq 'auto-update: off') { $folder = '' }
    Save-Settings $folder $on
}

# saved choice first, then the usual places relative to this script, then the default osu! install
function Find-SongsFolder {
    $saved = if (Test-Path -LiteralPath $settingsFile) { Get-Content -LiteralPath $settingsFile -TotalCount 1 }
    foreach ($p in $saved, (Join-Path $PSScriptRoot 'Songs'), (Join-Path (Split-Path $PSScriptRoot) 'Songs'), (Join-Path $env:LOCALAPPDATA 'osu!\Songs')) {
        if ($p -and (Test-Path -LiteralPath $p -PathType Container)) { return $p }
    }
}

function Use-SongsFolder($path) {
    $script:songs = $path
    $script:osuExe = @((Join-Path (Split-Path $path) 'osu!.exe'), (Join-Path $env:LOCALAPPDATA 'osu!\osu!.exe')) |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    $installed.Clear(); Update-Library
    $DestLabel.Text = "Save to: $($path.Replace($env:USERPROFILE, '~'))"; $DestLabel.ToolTip = $path   # ~ keeps your username out of screenshots
}

# Windows stamps the folder whenever a beatmap is added or removed, so checking for news costs nothing
function Test-SongsChanged { $script:songs -and [IO.Directory]::Exists($script:songs) -and [IO.Directory]::GetLastWriteTimeUtc($script:songs) -ne $script:songsSeen }

# reads which beatmaps are in the Songs folder and corrects the "In library" marks of the maps on screen
function Update-Library([switch]$Say) {
    if (-not $script:songs -or -not [IO.Directory]::Exists($script:songs)) { if ($Say) { $Status.Text = "Can't find your Songs folder. Choose it with Change... at the bottom right." }; return }
    $script:songsSeen = [IO.Directory]::GetLastWriteTimeUtc($script:songs)   # before reading: a map that arrives meanwhile is found next time
    $before = @($installed); $installed.Clear()
    foreach ($p in [IO.Directory]::EnumerateFileSystemEntries($script:songs)) {
        if ([IO.Path]::GetFileName($p) -match '^(\d+)(?!.*\.part$)') { [void]$installed.Add($Matches[1]) }   # .part = still downloading
    }
    foreach ($id in @($script:rows.Keys)) {
        $dl = $script:rows[$id].FindName('Dl'); $marked = $dl.FindName('Del').Visibility -eq 'Visible'
        if (-not $dl.IsEnabled) { continue }   # downloading right now
        if ($installed.Contains($id) -and -not $marked) { Set-Installed $dl } elseif ($marked -and -not $installed.Contains($id)) { Clear-Installed $dl }
    }
    $old = [Collections.Generic.HashSet[string]]::new([string[]]$before)
    $new = @($installed | Where-Object { -not $old.Contains($_) }).Count; $gone = @($before | Where-Object { -not $installed.Contains($_) }).Count
    if ($Say) { $Status.Text = "You have $($installed.Count) beatmaps: $new new, $gone removed since the last check." }
    elseif ($before.Count -and ($new -or $gone)) { $Status.Text = "Your Songs folder changed: $new new, $gone removed." }
}

function Select-SongsFolder {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = [Windows.Forms.FolderBrowserDialog]::new()
    $dlg.Description = 'Choose your osu! Songs folder (where beatmaps are saved)'
    if ($script:songs) { $dlg.SelectedPath = $script:songs }
    if ($dlg.ShowDialog() -ne 'OK') { return }
    Save-Settings $dlg.SelectedPath (Test-AutoUpdate)
    Use-SongsFolder $dlg.SelectedPath
    Start-Search   # refresh the "In library" marks for the new folder
}

$script:sets = [Collections.ArrayList]::new()
$script:rows = @{}
$script:jobs = [Collections.ArrayList]::new()
$script:mode = -1; $script:rank = '1'; $script:sort = ''; $script:offset = 0; $script:searchId = 0; $script:pages = 0
$script:loading = $false; $script:hasMore = $true; $script:playBtn = $null

$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Title="osu! beatmap browser" Width="1020" Height="760" MinWidth="800" MinHeight="520" WindowStartupLocation="CenterScreen"
  Background="#16161D" Foreground="#E8E8F0" FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True">
 <Window.Resources>
  <Style TargetType="Button">
   <Setter Property="Background" Value="#FF66AA"/><Setter Property="Foreground" Value="White"/>
   <Setter Property="Padding" Value="14,7"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FontWeight" Value="SemiBold"/>
   <Setter Property="Template"><Setter.Value>
    <ControlTemplate TargetType="Button">
     <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
      <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
     </Border>
     <ControlTemplate.Triggers>
      <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.85"/></Trigger>
      <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.6"/></Trigger>
     </ControlTemplate.Triggers>
    </ControlTemplate>
   </Setter.Value></Setter>
  </Style>
  <Style TargetType="ToggleButton">
   <Setter Property="Foreground" Value="#C8C8D8"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,0,6,0"/>
   <Setter Property="Template"><Setter.Value>
    <ControlTemplate TargetType="ToggleButton">
     <Border x:Name="b" Background="#24242E" CornerRadius="14" Padding="12,5"><ContentPresenter/></Border>
     <ControlTemplate.Triggers>
      <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#30303C"/></Trigger>
      <Trigger Property="IsChecked" Value="True"><Setter TargetName="b" Property="Background" Value="#FF66AA"/><Setter Property="Foreground" Value="White"/></Trigger>
     </ControlTemplate.Triggers>
    </ControlTemplate>
   </Setter.Value></Setter>
  </Style>
  <Style TargetType="RadioButton" BasedOn="{StaticResource {x:Type ToggleButton}}"/>
  <Style TargetType="TextBox">
   <Setter Property="Background" Value="#24242E"/><Setter Property="Foreground" Value="#E8E8F0"/><Setter Property="BorderBrush" Value="#34343F"/>
   <Setter Property="Padding" Value="10,8"/><Setter Property="CaretBrush" Value="White"/><Setter Property="FontSize" Value="14"/><Setter Property="VerticalContentAlignment" Value="Center"/>
  </Style>
  <Style x:Key="Label" TargetType="TextBlock">
   <Setter Property="Foreground" Value="#6E6E85"/><Setter Property="FontSize" Value="11"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Margin" Value="2,0,0,6"/>
  </Style>
 </Window.Resources>
 <Grid Margin="16">
  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
  <Grid>
   <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
   <TextBox x:Name="Search"/>
   <TextBlock x:Name="Hint" Text="Search title, artist, mapper or tags... (empty = newest)" Foreground="#6E6E85" FontSize="14" Margin="13,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
   <Button x:Name="Go" Grid.Column="1" Content="Search" Margin="8,0,0,0" Padding="24,8"/>
   <Button x:Name="StudioBtn" Grid.Column="2" Content="Check out Skin Studio" Background="#2E2E3A" Margin="8,0,0,0"
           ToolTip="Our other free app: build your own osu! skin from the skins you have (opens its GitHub page)"/>
   <Button x:Name="UpdBtn" Grid.Column="3" Background="#2E2E3A" Margin="8,0,0,0" ToolTip="Check GitHub for a newer version, and choose if the app updates itself">
    <TextBlock x:Name="UpdLabel" Text="Update"/>
   </Button>
   <Popup x:Name="UpdPopup" PlacementTarget="{Binding ElementName=UpdBtn}" Placement="Bottom" VerticalOffset="6" StaysOpen="False" AllowsTransparency="True">
    <Border Background="#24242E" BorderBrush="#45455A" BorderThickness="1" CornerRadius="8" Padding="16" Width="350">
     <StackPanel>
      <TextBlock x:Name="UpdText" TextWrapping="Wrap" Foreground="#E8E8F0"/>
      <Button x:Name="UpdGo" Margin="0,12,0,0" HorizontalAlignment="Left" Visibility="Collapsed"/>
      <CheckBox x:Name="UpdAuto" Margin="0,14,0,0" Foreground="#C8C8D8" VerticalContentAlignment="Center" Content="Update automatically when the app starts" ToolTip="Downloads changed files from github.com/FirdausYudha/Osu-Beatmap-Browser. Your beatmaps and settings are not touched, and the old version is kept in the backups folder."/>
     </StackPanel>
    </Border>
   </Popup>
  </Grid>
  <WrapPanel Grid.Row="1" Margin="0,14,0,6">
   <StackPanel Margin="0,0,28,8">
    <TextBlock Text="SORT" Style="{StaticResource Label}"/>
    <StackPanel x:Name="SortPanel" Orientation="Horizontal">
     <RadioButton GroupName="s" Tag="" Content="Newest" IsChecked="True"/>
     <RadioButton GroupName="s" Tag="play_count:desc" Content="Most played" ToolTip="Closest thing to most downloaded: the mirror has no download counts"/>
     <RadioButton GroupName="s" Tag="favourite_count:desc" Content="Most favourited"/>
     <RadioButton GroupName="s" Tag="last_updated:desc" Content="Recently updated"/>
    </StackPanel>
   </StackPanel>
   <StackPanel Margin="0,0,28,8">
    <TextBlock Text="SHOW" Style="{StaticResource Label}"/>
    <ToggleButton x:Name="Featured" Content="Featured Artist only" HorizontalAlignment="Left"
                  ToolTip="Only maps of songs licensed through osu!'s Featured Artist program"/>
   </StackPanel>
   <StackPanel Margin="0,0,28,8">
    <TextBlock Text="MODE" Style="{StaticResource Label}"/>
    <StackPanel x:Name="ModePanel" Orientation="Horizontal">
     <RadioButton GroupName="m" Tag="-1" Content="All" IsChecked="True"/>
     <RadioButton GroupName="m" Tag="0" Content="osu!"/>
     <RadioButton GroupName="m" Tag="1" Content="taiko"/>
     <RadioButton GroupName="m" Tag="2" Content="catch"/>
     <RadioButton GroupName="m" Tag="3" Content="mania"/>
    </StackPanel>
   </StackPanel>
   <StackPanel Margin="0,0,28,8">
    <TextBlock Text="STATUS" Style="{StaticResource Label}"/>
    <StackPanel x:Name="RankPanel" Orientation="Horizontal">
     <RadioButton GroupName="r" Tag="" Content="Any"/>
     <RadioButton GroupName="r" Tag="1" Content="Ranked" IsChecked="True"/>
     <RadioButton GroupName="r" Tag="4" Content="Loved"/>
     <RadioButton GroupName="r" Tag="3" Content="Qualified"/>
     <RadioButton GroupName="r" Tag="0" Content="Pending"/>
     <RadioButton GroupName="r" Tag="-2" Content="Graveyard"/>
    </StackPanel>
   </StackPanel>
   <StackPanel Width="260" Margin="0,0,0,8">
    <TextBlock x:Name="StarLabel" Text="STARS  0.0 - 10+" Style="{StaticResource Label}"/>
    <Grid>
     <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
     <Slider x:Name="MinStar" Minimum="0" Maximum="10" Value="0" TickFrequency="0.1" IsSnapToTickEnabled="True" ToolTip="Minimum stars"/>
     <Slider x:Name="MaxStar" Grid.Column="1" Minimum="0" Maximum="10" Value="10" TickFrequency="0.1" IsSnapToTickEnabled="True" Margin="10,0,0,0" ToolTip="Maximum stars (10 = no limit)"/>
    </Grid>
   </StackPanel>
  </WrapPanel>
  <ScrollViewer x:Name="Scroll" Grid.Row="2" VerticalScrollBarVisibility="Auto">
   <StackPanel>
    <StackPanel x:Name="List"/>
    <Button x:Name="More" Content="Load more" HorizontalAlignment="Center" Background="#2E2E3A" Margin="0,4,0,8" Visibility="Collapsed"/>
   </StackPanel>
  </ScrollViewer>
  <Grid Grid.Row="3" Margin="0,12,0,0">
   <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
   <TextBlock x:Name="Status" ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}" Foreground="#9A9AB0" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
   <StackPanel Grid.Column="1" Orientation="Horizontal">
    <CheckBox x:Name="AutoImport" Content="Import into osu! right away" IsChecked="True" Foreground="#C8C8D8" VerticalAlignment="Center" Margin="0,0,14,0"
              ToolTip="Opens the .osz with osu!.exe after download (starts osu! if it is closed)"/>
    <TextBlock x:Name="DestLabel" Text="Save to: (not set)" Foreground="#6E6E85" VerticalAlignment="Center" MaxWidth="180" TextTrimming="CharacterEllipsis" Margin="0,0,8,0"/>
    <Button x:Name="Refresh" Content="&#xE72C;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontWeight="Normal" Padding="10,7" AutomationProperties.Name="Refresh beatmaps" Background="#2E2E3A" Margin="0,0,6,0" ToolTip="Look for new and removed beatmaps in your Songs folder (F5). This also happens by itself when you come back to this window."/>
    <Button x:Name="ChangeDest" Content="Change..." Background="#2E2E3A" Margin="0,0,6,0" ToolTip="Choose the osu! Songs folder"/>
    <Button x:Name="OpenSongs" Content="Open" Background="#2E2E3A" ToolTip="Open the Songs folder"/>
   </StackPanel>
  </Grid>
 </Grid>
</Window>
'@

$rowXaml = @'
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Background="#1F1F28" CornerRadius="8" Margin="0,0,0,8" Padding="10">
 <Grid>
  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
  <Border x:Name="Cover" Width="76" Height="76" CornerRadius="6" Background="#2A2A36" VerticalAlignment="Top"/>
  <StackPanel Grid.Column="1" Margin="14,0" VerticalAlignment="Center">
   <DockPanel>
    <Border x:Name="Badge" DockPanel.Dock="Left" CornerRadius="4" Padding="6,1" Margin="0,0,8,0" VerticalAlignment="Center">
     <TextBlock x:Name="BadgeText" FontSize="10" FontWeight="Bold"/>
    </Border>
    <TextBlock x:Name="Title" FontSize="15" FontWeight="SemiBold" Cursor="Hand" TextTrimming="CharacterEllipsis" ToolTip="Open on osu.ppy.sh"/>
   </DockPanel>
   <TextBlock x:Name="Meta" Foreground="#9A9AB0" Margin="0,3,0,7" TextTrimming="CharacterEllipsis"/>
   <WrapPanel x:Name="Chips"/>
  </StackPanel>
  <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
   <Button x:Name="Play" Width="40" Padding="0,7" Background="#2E2E3A" Margin="0,0,8,0" ToolTip="Preview"/>
   <Button x:Name="Del" Width="40" Padding="0,7" Background="#2E2E3A" Foreground="#FF8A9B" Margin="0,0,8,0" Content="&#xE74D;" Visibility="Collapsed"
           FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontWeight="Normal" ToolTip="Delete from osu! (moves it to the Recycle Bin)" AutomationProperties.Name="Delete from osu!"/>
   <Button x:Name="Dl" MinWidth="128" Content="Download"/>
  </StackPanel>
 </Grid>
</Border>
'@

function Add-Job($job) { [void]$script:jobs.Add($job); $timer.Start() }   # timer only runs while work is pending

function Get-StarColor([double]$s) {
    if ($s -lt 2) { '#4FC0FF' } elseif ($s -lt 2.7) { '#4FFFD5' } elseif ($s -lt 4) { '#F6F05C' }
    elseif ($s -lt 5.3) { '#FF8068' } elseif ($s -lt 6.5) { '#FF4E6F' } elseif ($s -lt 8) { '#6563DE' } else { '#18158E' }
}

function New-Chip($d) {
    $s = [double]$d.difficulty_rating
    $tb = [Windows.Controls.TextBlock]::new()
    $prefix = if ($script:mode -lt 0) { "$($MODES[$d.mode_int]) " } else { '' }
    $tb.Text = '{0}{1} {2:N2}' -f $prefix, $STAR, $s
    $tb.FontSize = 11; $tb.FontWeight = 'SemiBold'
    $fg = B $(if ($s -ge 6.5) { '#FFD966' } else { '#16161D' })
    $tb.Foreground = $fg

    # stats under the star rating inside the chip, only the ones that matter for that mode
    $stats = [Windows.Controls.TextBlock]::new()
    $stats.Text = switch ($d.mode_int) {
        1 { "OD $($d.accuracy)  HP $($d.drain)" }                              # taiko
        2 { "CS $($d.cs)  AR $($d.ar)  HP $($d.drain)" }                       # catch
        3 { "$($d.cs)K  OD $($d.accuracy)  HP $($d.drain)" }                   # mania: CS = key count
        default { "CS $($d.cs)  AR $($d.ar)  OD $($d.accuracy)  HP $($d.drain)" }
    }
    $stats.FontSize = 10; $stats.Foreground = $fg; $stats.Opacity = 0.8

    $inner = [Windows.Controls.StackPanel]::new()
    [void]$inner.Children.Add($tb); [void]$inner.Children.Add($stats)

    $chip = [Windows.Controls.Border]::new()
    $chip.Background = B (Get-StarColor $s)
    $chip.CornerRadius = [Windows.CornerRadius]::new(7)
    $chip.Padding = [Windows.Thickness]::new(8, 3, 8, 3)
    $chip.Margin = [Windows.Thickness]::new(0, 0, 6, 6)
    $chip.ToolTip = $d.version   # difficulty name stays available on hover
    $chip.Child = $inner
    $chip
}

function Set-Installed($btn) {
    $btn.Content = "$CHECK In library"
    $btn.Background = B '#2E5E3A'
    $btn.IsHitTestVisible = $false
    $btn.FindName('Del').Visibility = 'Visible'
}

function Clear-Installed($btn) {
    $btn.Content = 'Download'; $btn.Background = B '#FF66AA'; $btn.IsHitTestVisible = $true
    $btn.FindName('Del').Visibility = 'Collapsed'
}

function Confirm-Delete($text) { [Windows.MessageBox]::Show($win, $text, 'Delete beatmap', 'YesNo', 'Warning', 'No') -eq 'Yes' }

# everything osu! keeps for a set: the "<id> Artist - Title" folder, and an .osz that isn't imported yet
function Remove-Beatmap($del) {
    $dl = $del.FindName('Dl'); $id = "$($dl.Tag.id)"
    $items = @(Get-ChildItem -LiteralPath $script:songs -Filter "$id*" | Where-Object { $_.Name -match "^$id(\D|$)" })
    if ($items.Count) {
        $names = ($items | ForEach-Object { $_.Name }) -join "`n"
        if (-not (Confirm-Delete "Delete this beatmap with all its difficulties?`n`n$names`n`nIt moves to the Recycle Bin, so you can restore it from there.")) { return }
    }
    # AllDialogs: Windows itself warns when something is too big for the Recycle Bin and would be gone for good
    $err = $null
    foreach ($i in $items) {
        try {
            if ($i.PSIsContainer) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($i.FullName, 'AllDialogs', 'SendToRecycleBin') }
            else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($i.FullName, 'AllDialogs', 'SendToRecycleBin') }
        } catch { $err = $_.Exception.GetBaseException().Message }
    }
    if (@($items | Where-Object { Test-Path -LiteralPath $_.FullName }).Count) { $Status.Text = "Not deleted (is the map open in osu!?). $err"; return }
    [void]$installed.Remove($id)
    Clear-Installed $dl
    $Status.Text = if ($items.Count) { "Moved $($dl.Tag.title) to the Recycle Bin. Press F5 in osu! song select to update the list." } else { "$($dl.Tag.title) was already gone from your Songs folder." }
}

function New-Row($set) {
    $row = [Windows.Markup.XamlReader]::Parse($rowXaml)
    $id = "$($set.id)"

    $img = [Windows.Media.Imaging.BitmapImage]::new()
    $img.BeginInit(); $img.UriSource = [uri]$set.covers.'list@2x'; $img.DecodePixelWidth = 152; $img.EndInit()
    $brush = [Windows.Media.ImageBrush]::new($img); $brush.Stretch = 'UniformToFill'
    $row.FindName('Cover').Background = $brush

    $bg, $fg = switch -Regex ("$($set.status)") {
        '^(ranked|approved)$' { '#B3FF66', '#16161D'; break }
        '^loved$'             { '#FF66AB', '#FFFFFF'; break }
        '^qualified$'         { '#66CCFF', '#16161D'; break }
        '^(pending|wip)$'     { '#FFD966', '#16161D'; break }
        default               { '#3A3A46', '#B0B0C0' }
    }
    $row.FindName('Badge').Background = B $bg
    $badge = $row.FindName('BadgeText'); $badge.Text = "$($set.status)".ToUpper(); $badge.Foreground = B $fg

    $title = $row.FindName('Title'); $title.Text = $set.title; $title.Tag = $set
    $title.Add_MouseLeftButtonUp({ param($s) Start-Process "https://osu.ppy.sh/beatmapsets/$($s.Tag.id)" })

    $len = [int]($set.beatmaps | Measure-Object total_length -Maximum).Maximum
    $row.FindName('Meta').Text = "$($set.artist)${DOT}mapped by $($set.creator)$DOT$($set.bpm) BPM$DOT{0}:{1:00}" -f [math]::Floor($len / 60), ($len % 60)

    $play = $row.FindName('Play'); $play.Content = $ICON_PLAY; $play.Tag = $set
    if (-not $set.preview_url) { $play.IsEnabled = $false }
    $play.Add_Click({ param($s) Switch-Preview $s })

    $dl = $row.FindName('Dl'); $dl.Tag = $set
    if ($installed.Contains($id)) { Set-Installed $dl }
    $dl.Add_Click({ param($s) Start-Download $s })
    $row.FindName('Del').Add_Click({ param($s) Remove-Beatmap $s })
    $row
}

function Update-Filter {
    $min = $MinStar.Value
    $max = if ($MaxStar.Value -ge 10) { [double]::MaxValue } else { $MaxStar.Value }
    $StarLabel.Text = 'STARS  {0:N1} - {1}' -f $min, $(if ($MaxStar.Value -ge 10) { '10+' } else { '{0:N1}' -f $MaxStar.Value })
    $shown = 0
    foreach ($set in $script:sets) {
        $row = $script:rows["$($set.id)"]
        # track_id is only set on Featured Artist songs; the mirror can't filter on it, so it's done here
        $diffs = @(if (-not ($Featured.IsChecked -and -not $set.track_id)) {
                $set.beatmaps | Where-Object {
                    ($script:mode -lt 0 -or $_.mode_int -eq $script:mode) -and $_.difficulty_rating -ge $min -and $_.difficulty_rating -le $max
                } | Sort-Object difficulty_rating
            })
        $chips = $row.FindName('Chips'); $chips.Children.Clear()
        foreach ($d in $diffs) { [void]$chips.Children.Add((New-Chip $d)) }
        $row.Visibility = if ($diffs.Count) { 'Visible' } else { 'Collapsed' }
        if ($diffs.Count) { $shown++ }
    }
    if (-not $script:loading) {
        $Status.Text = if ($script:sets.Count) { "Showing $shown of $($script:sets.Count) loaded sets" } else { 'No results.' }
        # local filters can hide most of a page; fetch a few more pages so the list isn't empty
        if ($shown -lt 10 -and $script:hasMore -and $script:pages -lt 6) { Start-Search -More }
    }
}

function Start-Search([switch]$More) {
    if ($More) { if ($script:loading -or -not $script:hasMore) { return } }
    else {
        $script:searchId++; $script:offset = 0; $script:hasMore = $true; $script:pages = 0
        $script:sets.Clear(); $script:rows.Clear(); $List.Children.Clear(); $Scroll.ScrollToTop()
    }
    $script:loading = $true
    $url = "$api/v2/search?amount=$PAGE&offset=$($script:offset)"
    $q = $Search.Text.Trim()
    if ($q) { $url += '&query=' + [uri]::EscapeDataString($q) }
    if ($script:mode -ge 0) { $url += "&mode=$($script:mode)" }
    if ($script:rank -ne '') { $url += "&status=$($script:rank)" }
    $sort = if ($script:sort) { $script:sort } elseif ($script:rank -in '1', '3', '4') { 'ranked_date:desc' } else { 'last_updated:desc' }
    $url += "&sort=$sort"
    $Status.Text = 'Searching...'
    Add-Job (@{ Id = $script:searchId; Task = $http.GetByteArrayAsync($url); Done = ${function:Receive-Search} })
}

function Receive-Search($j) {
    if ($j.Id -ne $script:searchId) { return }   # a newer search replaced this one
    $script:loading = $false
    if ($j.Task.IsFaulted) { $Status.Text = "Search failed: $($j.Task.Exception.InnerException.Message)"; return }
    $new = @([Text.Encoding]::UTF8.GetString($j.Task.Result) | ConvertFrom-Json | ForEach-Object { $_ })
    $script:offset += $new.Count
    $script:hasMore = $new.Count -ge $PAGE
    $script:pages++
    foreach ($set in $new) {
        $id = "$($set.id)"
        if ($script:rows.ContainsKey($id)) { continue }
        [void]$script:sets.Add($set)
        $script:rows[$id] = New-Row $set
        [void]$List.Children.Add($script:rows[$id])
    }
    $More.Visibility = if ($script:hasMore) { 'Visible' } else { 'Collapsed' }
    Update-Filter
}

function Start-Download($btn) {
    if (-not $script:songs) { $Status.Text = 'Choose your Songs folder first (Change... at the bottom right).'; return }
    $set = $btn.Tag; $id = "$($set.id)"
    $name =("$id $($set.artist) - $($set.title).osz") -replace '[\\/:*?"<>|]', '_'
    $btn.IsEnabled = $false; $btn.Content = 'Connecting...'
    Add-Job (@{
            Btn = $btn; Id = $id; Name = $name; Path = (Join-Path $songs $name)
            Task = $http.GetAsync("$api/d/$id", [Net.Http.HttpCompletionOption]::ResponseHeadersRead)
            Done = ${function:Receive-Headers}
        })
}

function Receive-Headers($j) {
    try {
        if ($j.Task.IsFaulted) { throw $j.Task.Exception.InnerException }
        $resp = $j.Task.Result
        if (-not $resp.IsSuccessStatusCode) { throw "mirror returned HTTP $([int]$resp.StatusCode)" }
        $j.Total = $resp.Content.Headers.ContentLength
        $j.Tmp = "$($j.Path).part"
        $j.Fs = [IO.File]::Create($j.Tmp)
        $j.Task = $resp.Content.ReadAsStreamAsync().Result.CopyToAsync($j.Fs)
        $j.Done = ${function:Complete-Download}
        $j.Progress = ${function:Show-Progress}
        Add-Job ($j)
    } catch { Set-Failed $j $_ }
}

function Show-Progress($j) {
    # ponytail: reads Position while another thread writes; fine for a progress label, not for exact counts
    try {
        $done = $j.Fs.Position
        $j.Btn.Content = if ($j.Total) { '{0}%' -f [int](100 * $done / $j.Total) } else { '{0:N1} MB' -f ($done / 1MB) }
    } catch {}
}

function Complete-Download($j) {
    try {
        $j.Fs.Dispose()
        if ($j.Task.IsFaulted) { throw $j.Task.Exception.InnerException }
        if ([IO.File]::Exists($j.Path)) { [IO.File]::Delete($j.Path) }
        [IO.File]::Move($j.Tmp, $j.Path)
        [void]$installed.Add($j.Id)
        $j.Btn.IsEnabled = $true
        Set-Installed $j.Btn
        if ($AutoImport.IsChecked -and $script:osuExe) {
            Start-Process -FilePath $script:osuExe -ArgumentList "`"$($j.Path)`""
            $Status.Text = "Downloaded $($j.Name), sent to osu! for import."
        } else {
            $Status.Text = "Downloaded $($j.Name). Press F5 in osu! song select to import."
        }
    } catch {
        if ($j.Tmp) { Remove-Item -LiteralPath $j.Tmp -ErrorAction SilentlyContinue }
        Set-Failed $j $_
    }
}

function Set-Failed($j, $err) {
    $j.Btn.IsEnabled = $true
    $j.Btn.Content = 'Retry'
    $j.Btn.Background = B '#C0394F'
    $Status.Text = "Download failed ($($j.Name)): $err"
}

function Stop-Preview {
    $player.Pause(); $player.Source = $null
    if ($script:playBtn) { $script:playBtn.Content = $ICON_PLAY }
    $script:playBtn = $null
}

function Switch-Preview($btn) {
    $prev = $script:playBtn
    Stop-Preview
    if ($prev -eq $btn) { return }
    $u = "$($btn.Tag.preview_url)"
    if ($u.StartsWith('//')) { $u = "https:$u" }
    $player.Source = [Windows.Media.Core.MediaSource]::CreateFromUri([uri]$u)
    $player.Play()
    $btn.Content = $ICON_STOP; $script:playBtn = $btn
    # WinRT events fire on other threads, which PowerShell can't handle, so poll for the end instead
    Add-Job @{ Task = $never; Btn = $btn; Started = [DateTime]::Now; Progress = ${function:Watch-Preview}; Done = {} }
}

function Watch-Preview($j) {
    if ($script:playBtn -ne $j.Btn) { $j.Finished = $true; return }   # stopped, or another preview took over
    $s = $player.PlaybackSession
    $ended = $s.NaturalDuration.TotalSeconds -gt 0 -and $s.PlaybackState -eq 'Paused' -and
        $s.Position.TotalSeconds -ge $s.NaturalDuration.TotalSeconds - 0.5
    $stuck = $s.PlaybackState -ne 'Playing' -and ([DateTime]::Now - $j.Started).TotalSeconds -gt 30   # e.g. preview missing
    if ($ended -or $stuck) { Stop-Preview; $j.Finished = $true }
}

function Restart-App {
    Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$script:self`""
    $win.Close()
}

# ---------- updates (UI) ----------

# what the update box says, and its button: a label and what a click does
function Show-Update($text, $button, $do) {
    $UpdText.Text = $text; $script:updDo = $do
    $UpdGo.Content = $button; $UpdGo.Visibility = if ($button) { 'Visible' } else { 'Collapsed' }
}

# looks for an update in the background; -Install also installs it
function Start-Update([switch]$Install) {
    if ($script:upd) { return }
    Show-Update $(if ($Install) { 'Getting the newest version from GitHub...' } else { 'Checking GitHub...' })
    $sync = [hashtable]::Synchronized(@{ Swapping = $false })
    $code = ('Get-Web', 'Get-BlobSha', 'Set-LineEnds', 'Test-SameFile', 'Find-Update', 'Install-Update' | ForEach-Object { "function $_ {`n$((Get-Item "function:$_").Definition)`n}" }) -join "`n"
    $code = "param(`$dir, `$api, `$raw, `$install, `$sync)`n`$ErrorActionPreference = 'Stop'`n$code`n`$u = Find-Update `$dir `$api; `$u.Installed = `$false; if (`$install -and `$u.Files.Count) { Install-Update `$dir `$raw `$u `$sync; `$u.Installed = `$true }; `$u"
    $ps = [powershell]::Create(); [void]$ps.AddScript($code).AddArgument($PSScriptRoot).AddArgument($UPDATE_API).AddArgument($UPDATE_RAW).AddArgument([bool]$Install).AddArgument($sync)
    $script:upd = @{ PS = $ps; H = $ps.BeginInvoke(); Sync = $sync }
    $updTimer.Start()
}

function Watch-Update {
    $p = $script:upd; if (-not $p.H.IsCompleted) { return }
    $updTimer.Stop(); $script:upd = $null
    try { $u = @($p.PS.EndInvoke($p.H))[0]; if ($p.PS.HadErrors -and -not $u) { throw $p.PS.Streams.Error[0].Exception } }
    catch {
        $e = $_.Exception.GetBaseException(); $msg = $e.Message
        if ($e.Response -and [int]$e.Response.StatusCode -in 403, 429) { $msg = 'GitHub allows only so many checks an hour. Try again later.' } elseif ($e -is [Net.WebException]) { $msg = "Can't reach GitHub. $msg" }
        Show-Update $msg 'Try again' { Start-Update }; return
    } finally { $p.PS.Dispose() }
    $what = "$($u.Date): $($u.What)"
    if ($u.Installed) {
        Show-Update "Updated to the version of $what`n`nRestart the app to use it. The old version is in the backups folder." 'Restart now' { Invoke-UpdateRestart }
        $UpdLabel.Text = 'Restart to update'; $UpdBtn.Background = B '#FF66AA'; $Status.Text = 'The app was updated. Restart it when you are ready.'
        $script:updReady = $true
    } elseif (-not $u.Files.Count) { Show-Update "You have the newest version.`n$what" }
    elseif ($script:isGit) { Show-Update "GitHub has a different version ($what).`n`nThis folder is a Git copy, so the app won't overwrite your code. Use git pull instead." }
    else { Show-Update "A new version is available.`n$what" 'Install update' { Start-Update -Install } }
}

function Invoke-UpdateRestart {
    if (@($script:jobs | Where-Object { $_.Name }).Count -and [Windows.MessageBox]::Show($win, 'Restarting now cancels the downloads that are still running. Continue?', 'Restart', 'OKCancel', 'Warning') -ne 'OK') { return }
    Restart-App
}

try {
    (Get-Process -Id $PID).PriorityClass = 'BelowNormal'   # never compete with osu! for CPU
    # own taskbar group, so the taskbar shows this app's icon instead of PowerShell's
    Add-Type -Namespace Win -Name Shell -MemberDefinition '[DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);'
    [void][Win.Shell]::SetCurrentProcessExplicitAppUserModelID('osu-beatmap-browser')
    $win = [Windows.Markup.XamlReader]::Parse($mainXaml)
    $icon = Join-Path $PSScriptRoot 'assets\icon.ico'
    if (Test-Path -LiteralPath $icon) { $win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([IO.MemoryStream]::new([IO.File]::ReadAllBytes($icon)), 'None', 'OnLoad') }   # from memory, so an update can replace the file
    foreach ($n in 'Search', 'Hint', 'Go', 'ModePanel', 'RankPanel', 'StarLabel', 'MinStar', 'MaxStar', 'Scroll', 'List', 'More', 'Status', 'AutoImport', 'OpenSongs', 'ChangeDest', 'DestLabel', 'SortPanel', 'Featured', 'StudioBtn', 'Refresh', 'UpdBtn', 'UpdLabel', 'UpdPopup', 'UpdText', 'UpdGo', 'UpdAuto') {
        Set-Variable -Name $n -Value $win.FindName($n)
    }

    # previews use the modern Windows media engine; WPF's MediaPlayer needs the legacy Windows Media Player, often missing
    $null = [Windows.Media.Playback.MediaPlayer, Windows.Media.Playback, ContentType = WindowsRuntime]
    $null = [Windows.Media.Core.MediaSource, Windows.Media.Core, ContentType = WindowsRuntime]
    $player = [Windows.Media.Playback.MediaPlayer]::new(); $player.Volume = 0.4
    $never = [Threading.Tasks.TaskCompletionSource[bool]]::new().Task   # placeholder task for polled jobs

    # an error in any button handler shows in the status bar instead of closing the app
    $win.Dispatcher.Add_UnhandledException({ param($s, $e) $Status.Text = "Error: $($e.Exception.Message)"; $e.Handled = $true })

    # one timer polls every pending HTTP task, so the UI never blocks
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Add_Tick({
            foreach ($j in @($script:jobs)) {
                if ($j.Task.IsCompleted -or $j.Finished) { $script:jobs.Remove($j); & $j.Done $j }
                elseif ($j.Progress) { & $j.Progress $j }
            }
            if (-not $script:jobs.Count) { $timer.Stop() }
        })

    foreach ($rb in $ModePanel.Children) { $rb.Add_Checked({ param($s) $script:mode = [int]$s.Tag; Start-Search }) }
    foreach ($rb in $SortPanel.Children) { $rb.Add_Checked({ param($s) $script:sort = "$($s.Tag)"; Start-Search }) }
    $Featured.Add_Click({ Update-Filter })
    foreach ($rb in $RankPanel.Children) { $rb.Add_Checked({ param($s) $script:rank = "$($s.Tag)"; Start-Search }) }
    $MinStar.Add_ValueChanged({ if ($MinStar.Value -gt $MaxStar.Value) { $MaxStar.Value = $MinStar.Value }; Update-Filter })
    $MaxStar.Add_ValueChanged({ if ($MaxStar.Value -lt $MinStar.Value) { $MinStar.Value = $MaxStar.Value }; Update-Filter })
    $Search.Add_TextChanged({ $Hint.Visibility = if ($Search.Text) { 'Hidden' } else { 'Visible' } })
    $Search.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { Start-Search } })
    $Go.Add_Click({ Start-Search })
    $More.Add_Click({ Start-Search -More })
    $Scroll.Add_ScrollChanged({
            param($s, $e)
            if ($e.ExtentHeight -gt 0 -and $e.VerticalOffset + $e.ViewportHeight -ge $e.ExtentHeight - 300) { Start-Search -More }
        })
    $OpenSongs.Add_Click({ if ($script:songs) { Start-Process explorer.exe -ArgumentList "`"$($script:songs)`"" } })
    $ChangeDest.Add_Click({ Select-SongsFolder })
    $StudioBtn.Add_Click({ Start-Process 'https://github.com/FirdausYudha/Osu-Skin-Studio' })
    $script:self = $PSCommandPath
    $script:upd = $null; $script:updDo = $null; $script:updReady = $false; $script:isGit = Test-Path -LiteralPath (Join-Path $PSScriptRoot '.git')
    $updTimer = [Windows.Threading.DispatcherTimer]::new(); $updTimer.Interval = [TimeSpan]::FromMilliseconds(200); $updTimer.Add_Tick({ Watch-Update })
    $UpdAuto.IsChecked = (Test-AutoUpdate) -and -not $script:isGit; $UpdAuto.IsEnabled = -not $script:isGit
    $UpdAuto.Add_Click({ try { Set-AutoUpdate ([bool]$UpdAuto.IsChecked) } catch { $Status.Text = "Couldn't save that: $($_.Exception.Message)" } })
    $UpdGo.Add_Click({ & $script:updDo })
    $UpdBtn.Add_Click({ $UpdPopup.IsOpen = $true; if (-not $script:updReady) { Start-Update } })
    $Refresh.Add_Click({ Update-Library -Say })
    $win.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'F5') { $e.Handled = $true; Update-Library -Say } })
    $win.Add_Activated({ if (Test-SongsChanged) { Update-Library } })   # back from osu! or Explorer: pick up new beatmaps
    $found = Find-SongsFolder
    if ($found) { Use-SongsFolder $found }
    $win.Add_ContentRendered({ $Search.Focus(); if (-not $script:songs) { Select-SongsFolder } else { Start-Search }; if ($UpdAuto.IsChecked) { Start-Update -Install } })
    $win.Add_Closed({ if ($script:upd) { $n = 0; while ($script:upd.Sync.Swapping -and $n++ -lt 100) { Start-Sleep -Milliseconds 50 } }; $timer.Stop(); $player.Dispose(); $http.Dispose() })

    [void]$win.ShowDialog()
} catch {
    [Windows.MessageBox]::Show("$_`n`n$($_.ScriptStackTrace)", 'osu! beatmap browser') | Out-Null
}
