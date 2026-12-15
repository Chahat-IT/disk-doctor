<#
  Disk Doctor - find what is filling your drives, what is using your RAM, check scheduled tasks for malware, and clean safe junk.
  Double-click "Start Disk Doctor.bat" to run. Works on Windows 10 / 11, no install needed.
#>
param([switch]$NoElevate)

# ---------- Ask for Administrator rights (needed to see and clean system folders) ----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $NoElevate) {
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-STA','-WindowStyle','Hidden','-File',"`"$PSCommandPath`"") -ErrorAction Stop
        exit
    } catch {
        # User said No to the prompt: carry on with limited rights
    }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic

if (-not ('DiskScanner' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Collections.Generic;
using System.Threading;

public class DirNode
{
    public string Path;
    public string Name;
    public long Size;          // total size including subfolders
    public long OwnFilesSize;  // files directly inside this folder
    public long FileCount;     // total files including subfolders
    public bool Denied;
    public DirNode Parent;
    public List<DirNode> Children = new List<DirNode>();
}

public class FileEntry
{
    public string Path;
    public string Name;
    public string Folder;
    public long Size;
    public DateTime Modified;
}

public class ExtStat
{
    public string Ext;
    public long Size;
    public long Count;
}

public class DiskScanner
{
    public volatile bool Cancel;
    public volatile bool Done;
    public long FilesScanned;
    public long BytesScanned;
    public long FoldersDenied;
    public string Current = "";
    public string ErrorText = "";
    public DirNode Root;
    public List<FileEntry> TopFiles = new List<FileEntry>();
    public List<ExtStat> Extensions = new List<ExtStat>();
    public int TopN = 300;

    private List<FileEntry> candidates = new List<FileEntry>();
    private long threshold = 0;
    private Dictionary<string, ExtStat> ext = new Dictionary<string, ExtStat>(StringComparer.OrdinalIgnoreCase);

    public void Start(string rootPath)
    {
        Thread t = new Thread(delegate () { Run(rootPath); });
        t.IsBackground = true;
        t.Start();
    }

    public void Run(string rootPath)
    {
        List<DirNode> all = new List<DirNode>();
        try
        {
            Root = new DirNode();
            Root.Path = rootPath;
            Root.Name = rootPath;
            Stack<DirNode> stack = new Stack<DirNode>();
            stack.Push(Root);
            while (stack.Count > 0 && !Cancel)
            {
                DirNode node = stack.Pop();
                all.Add(node);
                Current = node.Path;
                DirectoryInfo di = new DirectoryInfo(node.Path);
                try
                {
                    foreach (FileSystemInfo fsi in di.EnumerateFileSystemInfos())
                    {
                        if (Cancel) break;
                        DirectoryInfo sub = fsi as DirectoryInfo;
                        if (sub != null)
                        {
                            // Skip junctions / symlinks so nothing is counted twice
                            if ((sub.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                            DirNode child = new DirNode();
                            child.Path = sub.FullName;
                            child.Name = sub.Name;
                            child.Parent = node;
                            node.Children.Add(child);
                            stack.Push(child);
                        }
                        else
                        {
                            FileInfo fi = (FileInfo)fsi;
                            long len = 0;
                            try { len = fi.Length; } catch { }
                            node.OwnFilesSize += len;
                            node.FileCount++;
                            FilesScanned++;
                            BytesScanned += len;
                            AddCandidate(fi, len);
                            AddExt(fi.Extension, len);
                        }
                    }
                }
                catch (Exception)
                {
                    node.Denied = true;
                    FoldersDenied++;
                }
            }
        }
        catch (Exception ex)
        {
            ErrorText = ex.Message;
        }
        finally
        {
            // Roll sizes up from the deepest folders to the root
            for (int i = all.Count - 1; i >= 0; i--)
            {
                DirNode n = all[i];
                n.Size += n.OwnFilesSize;
                if (n.Parent != null)
                {
                    n.Parent.Size += n.Size;
                    n.Parent.FileCount += n.FileCount;
                }
            }
            foreach (DirNode n in all)
                n.Children.Sort(delegate (DirNode a, DirNode b) { return b.Size.CompareTo(a.Size); });

            candidates.Sort(delegate (FileEntry a, FileEntry b) { return b.Size.CompareTo(a.Size); });
            if (candidates.Count > TopN) candidates.RemoveRange(TopN, candidates.Count - TopN);
            TopFiles = candidates;

            List<ExtStat> el = new List<ExtStat>(ext.Values);
            el.Sort(delegate (ExtStat a, ExtStat b) { return b.Size.CompareTo(a.Size); });
            Extensions = el;
            Done = true;
        }
    }

    private void AddCandidate(FileInfo fi, long len)
    {
        if (candidates.Count >= TopN && len <= threshold) return;
        FileEntry e = new FileEntry();
        e.Path = fi.FullName;
        e.Name = fi.Name;
        e.Folder = fi.DirectoryName;
        e.Size = len;
        try { e.Modified = fi.LastWriteTime; } catch { }
        candidates.Add(e);
        if (candidates.Count >= TopN * 2)
        {
            candidates.Sort(delegate (FileEntry a, FileEntry b) { return b.Size.CompareTo(a.Size); });
            candidates.RemoveRange(TopN, candidates.Count - TopN);
            threshold = candidates[candidates.Count - 1].Size;
        }
    }

    private void AddExt(string e, long len)
    {
        if (string.IsNullOrEmpty(e)) e = "(no extension)";
        ExtStat s;
        if (!ext.TryGetValue(e, out s))
        {
            s = new ExtStat();
            s.Ext = e.ToLowerInvariant();
            ext[e] = s;
        }
        s.Size += len;
        s.Count++;
    }
}

public static class DiskTools
{
    public static string Fmt(long bytes)
    {
        double b = bytes;
        string[] u = { "B", "KB", "MB", "GB", "TB" };
        int i = 0;
        while (b >= 1024 && i < u.Length - 1) { b /= 1024; i++; }
        return (i == 0 ? b.ToString("0") : b.ToString("0.0")) + " " + u[i];
    }

    public static string Bar(long part, long whole, int width)
    {
        if (whole <= 0) return "";
        int n = (int)Math.Round((double)part / whole * width);
        if (n < 0) n = 0;
        if (n > width) n = width;
        return new string('█', n) + new string('░', width - n);
    }

    // Size of a folder (or a single file), optionally only files matching a pattern
    public static long Measure(string path, string pattern)
    {
        if (string.IsNullOrEmpty(pattern)) pattern = "*";
        try
        {
            if (File.Exists(path)) return new FileInfo(path).Length;
            if (!Directory.Exists(path)) return 0;
        }
        catch { return 0; }
        long total = 0;
        Stack<string> st = new Stack<string>();
        st.Push(path);
        bool top = true;
        while (st.Count > 0)
        {
            string d = st.Pop();
            try
            {
                foreach (string f in Directory.EnumerateFiles(d, top || pattern == "*" ? pattern : "*"))
                {
                    try { total += new FileInfo(f).Length; } catch { }
                }
            }
            catch { }
            if (pattern == "*")
            {
                try
                {
                    foreach (string s in Directory.EnumerateDirectories(d))
                    {
                        try
                        {
                            if ((new DirectoryInfo(s).Attributes & FileAttributes.ReparsePoint) != 0) continue;
                        }
                        catch { continue; }
                        st.Push(s);
                    }
                }
                catch { }
            }
            top = false;
        }
        return total;
    }

    // Deletes the CONTENTS of a folder (never the folder itself), skipping files in use.
    // Returns bytes actually freed.
    public static long Clean(string path, string pattern)
    {
        if (string.IsNullOrEmpty(pattern)) pattern = "*";
        long freed = 0;
        try
        {
            if (File.Exists(path))
            {
                long l = new FileInfo(path).Length;
                File.SetAttributes(path, FileAttributes.Normal);
                File.Delete(path);
                return l;
            }
            if (!Directory.Exists(path)) return 0;
        }
        catch { return 0; }

        if (pattern != "*")
        {
            try
            {
                foreach (string f in Directory.EnumerateFiles(path, pattern))
                    freed += TryDeleteFile(f);
            }
            catch { }
            return freed;
        }

        List<string> dirs = new List<string>();
        Stack<string> st = new Stack<string>();
        st.Push(path);
        while (st.Count > 0)
        {
            string d = st.Pop();
            try
            {
                foreach (string f in Directory.EnumerateFiles(d)) freed += TryDeleteFile(f);
            }
            catch { }
            try
            {
                foreach (string s in Directory.EnumerateDirectories(d))
                {
                    try
                    {
                        if ((new DirectoryInfo(s).Attributes & FileAttributes.ReparsePoint) != 0) continue;
                    }
                    catch { continue; }
                    dirs.Add(s);
                    st.Push(s);
                }
            }
            catch { }
        }
        // Remove now-empty subfolders, deepest first
        dirs.Sort(delegate (string a, string b) { return b.Length.CompareTo(a.Length); });
        foreach (string d in dirs)
        {
            try { Directory.Delete(d, false); } catch { }
        }
        return freed;
    }

    private static long TryDeleteFile(string f)
    {
        try
        {
            long l = new FileInfo(f).Length;
            File.SetAttributes(f, FileAttributes.Normal);
            File.Delete(f);
            return l;
        }
        catch { return 0; }
    }
}

'@
}

[System.Windows.Forms.Application]::EnableVisualStyles()
$fmt = { param($b) [DiskTools]::Fmt([long]$b) }

# ---------- Helpers ----------
function Get-DriveList {
    $map = @{}
    try {
        Get-Partition -ErrorAction Stop | Where-Object { $_.DriveLetter } | ForEach-Object {
            $d = Get-Disk -Number $_.DiskNumber -ErrorAction SilentlyContinue
            $map[[string]$_.DriveLetter] = "Disk $($_.DiskNumber): $($d.FriendlyName)"
        }
    } catch {}
    [System.IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and ($_.DriveType -eq 'Fixed' -or $_.DriveType -eq 'Removable') } | ForEach-Object {
        $letter = $_.Name.Substring(0,1)
        $used = $_.TotalSize - $_.TotalFreeSpace
        $label = if ($_.VolumeLabel) { $_.VolumeLabel } else { 'Local Disk' }
        $phys = if ($map.ContainsKey($letter)) { "  [$($map[$letter])]" } else { '' }
        [pscustomobject]@{
            Root = $_.Name
            Text = "{0}  {1}  -  {2} used of {3}, {4} free{5}" -f $_.Name, $label, (& $fmt $used), (& $fmt $_.TotalSize), (& $fmt $_.TotalFreeSpace), $phys
        }
    }
}

$protected = @(
    $env:windir, "$env:windir\System32", $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData,
    "$env:SystemDrive\Users", $env:USERPROFILE, "$env:SystemDrive\Recovery", "$env:SystemDrive\System Volume Information"
) | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\').ToLower() }

function Test-Unsafe([string]$path) {
    $p = $path.TrimEnd('\').ToLower()
    if ($p.Length -le 3) { return "This is a whole drive." }
    if ($protected -contains $p) { return "This is a core Windows or system folder." }
    if ($p.StartsWith(($env:windir.ToLower() + '\'))) { return "This is inside the Windows folder. Deleting it can break Windows. Use the Clean Up tab instead." }
    $name = [System.IO.Path]::GetFileName($p)
    if (@('pagefile.sys','hiberfil.sys','swapfile.sys') -contains $name) { return "This is a Windows system file. See the tip in the Note column instead of deleting it." }
    return $null
}

function Remove-Path([string]$path, [bool]$isDir, [bool]$permanent) {
    $why = Test-Unsafe $path
    if ($why) { [System.Windows.Forms.MessageBox]::Show("Disk Doctor will not delete this.`n`n$path`n`n$why", 'Blocked', 'OK', 'Warning') | Out-Null; return $false }
    $how = if ($permanent) { "PERMANENTLY delete (cannot be undone)" } else { "move to the Recycle Bin" }
    $r = [System.Windows.Forms.MessageBox]::Show("Are you sure you want to $how :`n`n$path", 'Confirm delete', 'YesNo', 'Warning')
    if ($r -ne 'Yes') { return $false }
    $mode = if ($permanent) { [Microsoft.VisualBasic.FileIO.RecycleOption]::DeletePermanently } else { [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin }
    try {
        if ($isDir) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($path, 'OnlyErrorDialogs', $mode) }
        else        { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path, 'OnlyErrorDialogs', $mode) }
        if (-not $permanent) { $status.Text = "Moved to Recycle Bin. Space is freed when you empty the Recycle Bin (Clean Up tab)." }
        return $true
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not delete:`n$($_.Exception.Message)", 'Error', 'OK', 'Error') | Out-Null
        return $false
    }
}

function Get-FileNote([string]$name, [string]$folder) {
    switch -Wildcard ($name.ToLower()) {
        'hiberfil.sys' { return 'Hibernation file. Free it by running "powercfg /h off" as admin (turns off hibernate / Fast Startup).' }
        'pagefile.sys' { return 'Windows virtual memory. Do not delete. Can be resized in System > Advanced system settings > Performance.' }
        'swapfile.sys' { return 'Windows app swap file. Do not delete.' }
        'memory.dmp'   { return 'Crash dump. Safe to remove (Clean Up tab).' }
        '*.iso'        { return 'Disk image. Usually safe to delete once installed.' }
        '*.vhdx'       { return 'Virtual disk (WSL / Docker / Hyper-V). Delete only if you no longer use it.' }
        '*.vmdk'       { return 'Virtual machine disk. Delete only if you no longer use the VM.' }
        '*.msi'        { return 'Installer. Safe if it is in Downloads; do NOT delete from C:\Windows\Installer.' }
        '*.exe'        { if ($folder -like '*\Downloads*') { return 'Old installer in Downloads. Usually safe to delete.' } }
        '*.zip'        { return 'Archive. Delete if already extracted.' }
        '*.rar'        { return 'Archive. Delete if already extracted.' }
        '*.7z'         { return 'Archive. Delete if already extracted.' }
        '*.mp4'        { return 'Video.' }
        '*.mkv'        { return 'Video.' }
        '*.ost'        { return 'Outlook mailbox cache. Outlook rebuilds it; reduce "mail to keep offline" to shrink it.' }
        '*.pst'        { return 'Outlook data file. Back up before touching.' }
        '*.edb'        { return 'Windows Search index. Rebuild it in Indexing Options to shrink.' }
    }
    if ($folder -like '*\Windows\WinSxS*') { return 'Windows component store. Use "Windows component cleanup" in the Clean Up tab.' }
    if ($folder -like '*\Windows\Installer*') { return 'Needed to repair or uninstall programs. Do not delete by hand.' }
    if ($folder -like '*\System Volume Information*') { return 'System Restore points. Manage in System Protection settings.' }
    return ''
}

function New-List($columns) {
    $lv = New-Object System.Windows.Forms.ListView
    $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.GridLines = $true; $lv.HideSelection = $false
    $lv.Dock = 'Fill'; $lv.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    foreach ($c in $columns) { [void]$lv.Columns.Add($c[0], $c[1]) }
    return $lv
}

function New-Bar {
    $p = New-Object System.Windows.Forms.FlowLayoutPanel
    $p.Dock = 'Top'; $p.AutoSize = $true; $p.Padding = New-Object System.Windows.Forms.Padding(4); $p.WrapContents = $true
    return $p
}

function New-Btn([string]$text) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.AutoSize = $true; $b.Height = 30; $b.Padding = New-Object System.Windows.Forms.Padding(6,2,6,2)
    return $b
}

# ---------- Main window ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Disk Doctor  -  find what is filling your disk and RAM'
$form.Size = New-Object System.Drawing.Size(1200, 760)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$form.AutoScaleMode = 'Dpi'

$top = New-Bar
$lblDrive = New-Object System.Windows.Forms.Label; $lblDrive.Text = 'Drive:'; $lblDrive.AutoSize = $true; $lblDrive.Margin = New-Object System.Windows.Forms.Padding(3,9,3,3)
$cmbDrive = New-Object System.Windows.Forms.ComboBox; $cmbDrive.DropDownStyle = 'DropDownList'; $cmbDrive.Width = 620
$btnScan = New-Btn 'Scan drive'
$btnFolder = New-Btn 'Scan a folder...'
$btnStop = New-Btn 'Stop'; $btnStop.Enabled = $false
$btnAdmin = New-Btn 'Restart as Administrator'
$top.Controls.AddRange(@($lblDrive, $cmbDrive, $btnScan, $btnFolder, $btnStop))
if (-not $isAdmin) { $top.Controls.Add($btnAdmin) }

$status = New-Object System.Windows.Forms.Label
$status.Dock = 'Bottom'; $status.Height = 26; $status.Padding = New-Object System.Windows.Forms.Padding(6,5,6,0)
$status.BackColor = [System.Drawing.Color]::FromArgb(240,240,240)
$status.Text = if ($isAdmin) { 'Running as Administrator. Pick a drive and click Scan drive.' } else { 'Not running as Administrator: some system folders will be skipped. Pick a drive and click Scan drive.' }

$tabs = New-Object System.Windows.Forms.TabControl; $tabs.Dock = 'Fill'
$tabFolders = New-Object System.Windows.Forms.TabPage 'Biggest folders'
$tabFiles   = New-Object System.Windows.Forms.TabPage 'Biggest files'
$tabTypes   = New-Object System.Windows.Forms.TabPage 'File types'
$tabRam     = New-Object System.Windows.Forms.TabPage 'RAM usage'
$tabTasks   = New-Object System.Windows.Forms.TabPage 'Scheduled tasks'
$tabClean   = New-Object System.Windows.Forms.TabPage 'Clean up'
$tabs.TabPages.AddRange(@($tabFolders, $tabFiles, $tabTypes, $tabRam, $tabTasks, $tabClean))

# ---------- Biggest folders tab ----------
$fBar = New-Bar
$btnUp = New-Btn 'Up one level'; $btnUp.Enabled = $false
$btnOpenF = New-Btn 'Open in Explorer'
$lblPath = New-Object System.Windows.Forms.Label; $lblPath.AutoSize = $true; $lblPath.Margin = New-Object System.Windows.Forms.Padding(10,9,3,3)
$lblPath.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
$lblPath.Text = 'Double-click a folder to open it.'
$fBar.Controls.AddRange(@($btnUp, $btnOpenF, $lblPath))
$lvFolders = New-List @(@('Name',380), @('Size',110), @('% of parent',90), @('',190), @('Files',90), @('Full path',420))
$lvFolders.Columns[1].TextAlign = 'Right'; $lvFolders.Columns[2].TextAlign = 'Right'; $lvFolders.Columns[4].TextAlign = 'Right'
$tabFolders.Controls.Add($lvFolders); $tabFolders.Controls.Add($fBar); $lvFolders.BringToFront()

# ---------- Biggest files tab ----------
$lvFiles = New-List @(@('File',300), @('Size',100), @('Modified',130), @('Note',380), @('Folder',450))
$lvFiles.Columns[1].TextAlign = 'Right'
$hint = New-Object System.Windows.Forms.Label; $hint.Dock = 'Top'; $hint.Height = 24; $hint.Padding = New-Object System.Windows.Forms.Padding(6,5,0,0)
$hint.Text = 'Top 300 largest files. Right-click a file to open its folder or delete it.'
$tabFiles.Controls.Add($lvFiles); $tabFiles.Controls.Add($hint); $lvFiles.BringToFront()

# ---------- File types tab ----------
$lvTypes = New-List @(@('Type',160), @('Total size',120), @('',190), @('Number of files',130))
$lvTypes.Columns[1].TextAlign = 'Right'; $lvTypes.Columns[3].TextAlign = 'Right'
$tabTypes.Controls.Add($lvTypes)

# ---------- Shared right-click menu (folders + files) ----------
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = $menu.Items.Add('Open in Explorer')
$miCopy = $menu.Items.Add('Copy path')
[void]$menu.Items.Add('-')
$miRecycle = $menu.Items.Add('Delete (move to Recycle Bin)')
$miPerm = $menu.Items.Add('Delete permanently')
$lvFolders.ContextMenuStrip = $menu
$lvFiles.ContextMenuStrip = $menu

$script:scanner = $null
$script:current = $null

function Show-Folder($node) {
    $script:current = $node
    $lblPath.Text = "$($node.Path)   ($(& $fmt $node.Size))"
    $btnUp.Enabled = ($node.Parent -ne $null)
    $lvFolders.BeginUpdate(); $lvFolders.Items.Clear()
    $total = [Math]::Max($node.Size, 1)
    foreach ($c in $node.Children) {
        $it = New-Object System.Windows.Forms.ListViewItem($c.Name + $(if ($c.Denied) { '   (access denied)' } else { '' }))
        [void]$it.SubItems.Add((& $fmt $c.Size))
        [void]$it.SubItems.Add(('{0:0.0}%' -f ($c.Size * 100.0 / $total)))
        [void]$it.SubItems.Add([DiskTools]::Bar($c.Size, $total, 24))
        [void]$it.SubItems.Add(('{0:N0}' -f $c.FileCount))
        [void]$it.SubItems.Add($c.Path)
        $it.Tag = $c
        [void]$lvFolders.Items.Add($it)
    }
    if ($node.OwnFilesSize -gt 0) {
        $it = New-Object System.Windows.Forms.ListViewItem('[files directly in this folder]')
        [void]$it.SubItems.Add((& $fmt $node.OwnFilesSize))
        [void]$it.SubItems.Add(('{0:0.0}%' -f ($node.OwnFilesSize * 100.0 / $total)))
        [void]$it.SubItems.Add([DiskTools]::Bar($node.OwnFilesSize, $total, 24))
        [void]$it.SubItems.Add(''); [void]$it.SubItems.Add($node.Path)
        $it.ForeColor = [System.Drawing.Color]::Gray
        [void]$lvFolders.Items.Add($it)
    }
    $lvFolders.EndUpdate()
}

function Show-Results {
    $s = $script:scanner
    Show-Folder $s.Root
    $lvFiles.BeginUpdate(); $lvFiles.Items.Clear()
    foreach ($f in $s.TopFiles) {
        $it = New-Object System.Windows.Forms.ListViewItem($f.Name)
        [void]$it.SubItems.Add((& $fmt $f.Size))
        [void]$it.SubItems.Add($f.Modified.ToString('dd-MMM-yyyy'))
        [void]$it.SubItems.Add((Get-FileNote $f.Name $f.Folder))
        [void]$it.SubItems.Add($f.Folder)
        $it.Tag = $f
        [void]$lvFiles.Items.Add($it)
    }
    $lvFiles.EndUpdate()
    $lvTypes.BeginUpdate(); $lvTypes.Items.Clear()
    $tot = [Math]::Max($s.Root.Size, 1)
    foreach ($e in ($s.Extensions | Select-Object -First 200)) {
        $it = New-Object System.Windows.Forms.ListViewItem($e.Ext)
        [void]$it.SubItems.Add((& $fmt $e.Size))
        [void]$it.SubItems.Add([DiskTools]::Bar($e.Size, $tot, 24))
        [void]$it.SubItems.Add(('{0:N0}' -f $e.Count))
        [void]$lvTypes.Items.Add($it)
    }
    $lvTypes.EndUpdate()
}

$timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 300
$timer.Add_Tick({
    $s = $script:scanner
    if ($s -eq $null) { return }
    $cur = $s.Current; if ($cur.Length -gt 90) { $cur = '...' + $cur.Substring($cur.Length - 87) }
    $status.Text = "Scanning...  {0:N0} files, {1}   {2}" -f $s.FilesScanned, (& $fmt $s.BytesScanned), $cur
    if ($s.Done) {
        $timer.Stop()
        $btnScan.Enabled = $true; $btnFolder.Enabled = $true; $btnStop.Enabled = $false
        Show-Results
        $extra = if ($s.FoldersDenied -gt 0) { "  {0:N0} folders could not be read$(if (-not $isAdmin) { ' (run as Administrator to include them)' })." -f $s.FoldersDenied } else { '' }
        $status.Text = "Done. {0:N0} files, {1} total in {2}.{3}" -f $s.FilesScanned, (& $fmt $s.Root.Size), $s.Root.Path, $extra
        $tabs.SelectedTab = $tabFolders
    }
})

function Start-Scan([string]$path) {
    $script:scanner = New-Object DiskScanner
    $btnScan.Enabled = $false; $btnFolder.Enabled = $false; $btnStop.Enabled = $true
    $lvFolders.Items.Clear(); $lvFiles.Items.Clear(); $lvTypes.Items.Clear()
    $script:scanner.Start($path)
    $timer.Start()
}

$btnScan.Add_Click({ if ($cmbDrive.SelectedIndex -ge 0) { Start-Scan $script:drives[$cmbDrive.SelectedIndex].Root } })
$btnFolder.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Pick a folder to scan'
    if ($dlg.ShowDialog() -eq 'OK') { Start-Scan $dlg.SelectedPath }
})
$btnStop.Add_Click({ if ($script:scanner) { $script:scanner.Cancel = $true; $status.Text = 'Stopping... showing what was scanned so far.' } })
$btnAdmin.Add_Click({
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-STA','-WindowStyle','Hidden','-File',"`"$PSCommandPath`"") -ErrorAction Stop
        $form.Close()
    } catch {}
})

$lvFolders.Add_DoubleClick({
    if ($lvFolders.SelectedItems.Count -eq 0) { return }
    $n = $lvFolders.SelectedItems[0].Tag
    if ($n -ne $null -and $n.Children.Count -gt 0) { Show-Folder $n }
})
$lvFolders.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Back' -and $btnUp.Enabled) { Show-Folder $script:current.Parent } elseif ($e.KeyCode -eq 'Enter' -and $lvFolders.SelectedItems.Count -gt 0) { $n = $lvFolders.SelectedItems[0].Tag; if ($n -and $n.Children.Count -gt 0) { Show-Folder $n } } })
$btnUp.Add_Click({ if ($script:current -and $script:current.Parent) { Show-Folder $script:current.Parent } })
$btnOpenF.Add_Click({ if ($script:current) { Start-Process explorer.exe "`"$($script:current.Path)`"" } })

function Get-Selected {
    $lv = $menu.SourceControl
    if ($lv -eq $null -or $lv.SelectedItems.Count -eq 0) { return $null }
    $it = $lv.SelectedItems[0]
    if ($lv -eq $lvFolders) {
        if ($it.Tag -eq $null) { return [pscustomobject]@{ Path = $script:current.Path; IsDir = $true; Item = $null; Node = $null; Kind = 'self' } }
        return [pscustomobject]@{ Path = $it.Tag.Path; IsDir = $true; Item = $it; Node = $it.Tag; Kind = 'folder' }
    }
    return [pscustomobject]@{ Path = $it.Tag.Path; IsDir = $false; Item = $it; Node = $null; Kind = 'file' }
}

$miOpen.Add_Click({
    $sel = Get-Selected; if (-not $sel) { return }
    if ($sel.IsDir) { Start-Process explorer.exe "`"$($sel.Path)`"" } else { Start-Process explorer.exe "/select,`"$($sel.Path)`"" }
})
$miCopy.Add_Click({ $sel = Get-Selected; if ($sel) { [System.Windows.Forms.Clipboard]::SetText($sel.Path) } })
$deleteHandler = {
    param($permanent)
    $sel = Get-Selected; if (-not $sel -or $sel.Kind -eq 'self') { return }
    if (Remove-Path $sel.Path $sel.IsDir $permanent) {
        if ($sel.Node) {
            $n = $sel.Node; $p = $n.Parent
            [void]$p.Children.Remove($n)
            while ($p) { $p.Size -= $n.Size; $p = $p.Parent }
            Show-Folder $script:current
        } else {
            $lvFiles.Items.Remove($sel.Item)
        }
    }
}
$miRecycle.Add_Click({ & $deleteHandler $false })
$miPerm.Add_Click({ & $deleteHandler $true })

# ---------- RAM tab ----------
$rBar = New-Bar
$btnRamRefresh = New-Btn 'Refresh'
$chkAuto = New-Object System.Windows.Forms.CheckBox; $chkAuto.Text = 'Auto refresh every 5 sec'; $chkAuto.AutoSize = $true; $chkAuto.Margin = New-Object System.Windows.Forms.Padding(8,9,3,3)
$btnEnd = New-Btn 'End selected program'
$btnStartup = New-Btn 'Startup apps settings'
$lblRam = New-Object System.Windows.Forms.Label; $lblRam.AutoSize = $true; $lblRam.Margin = New-Object System.Windows.Forms.Padding(12,9,3,3)
$lblRam.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
$rBar.Controls.AddRange(@($btnRamRefresh, $chkAuto, $btnEnd, $btnStartup, $lblRam))
$lvRam = New-List @(@('Program',220), @('RAM in use',110), @('% of total RAM',110), @('',190), @('Windows',70), @('Description',420))
$lvRam.Columns[1].TextAlign = 'Right'; $lvRam.Columns[2].TextAlign = 'Right'; $lvRam.Columns[4].TextAlign = 'Right'
$tabRam.Controls.Add($lvRam); $tabRam.Controls.Add($rBar); $lvRam.BringToFront()

$critical = @('system','idle','registry','smss','csrss','wininit','winlogon','services','lsass','svchost','dwm','memory compression','fontdrvhost','lsaiso','secure system','msmpeng')

function Update-Ram {
    $os = Get-CimInstance Win32_OperatingSystem
    $totalB = [long]$os.TotalVisibleMemorySize * 1KB
    $freeB = [long]$os.FreePhysicalMemory * 1KB
    $usedB = $totalB - $freeB
    $lblRam.Text = "RAM: {0} used of {1} ({2:0}%), {3} free" -f (& $fmt $usedB), (& $fmt $totalB), ($usedB * 100.0 / $totalB), (& $fmt $freeB)
    $groups = Get-Process | Group-Object ProcessName | ForEach-Object {
        $ws = ($_.Group | Measure-Object WorkingSet64 -Sum).Sum
        $desc = ''
        foreach ($p in $_.Group) { try { if ($p.Description) { $desc = $p.Description; break } } catch {} }
        [pscustomobject]@{ Name = $_.Name; WS = [long]$ws; Count = $_.Count; Desc = $desc }
    } | Sort-Object WS -Descending | Select-Object -First 80
    $selName = if ($lvRam.SelectedItems.Count) { $lvRam.SelectedItems[0].Text } else { $null }
    $lvRam.BeginUpdate(); $lvRam.Items.Clear()
    foreach ($g in $groups) {
        $it = New-Object System.Windows.Forms.ListViewItem($g.Name)
        [void]$it.SubItems.Add((& $fmt $g.WS))
        [void]$it.SubItems.Add(('{0:0.0}%' -f ($g.WS * 100.0 / $totalB)))
        [void]$it.SubItems.Add([DiskTools]::Bar($g.WS, $totalB, 24))
        [void]$it.SubItems.Add([string]$g.Count)
        [void]$it.SubItems.Add($g.Desc)
        if ($critical -contains $g.Name.ToLower()) { $it.ForeColor = [System.Drawing.Color]::Gray }
        [void]$lvRam.Items.Add($it)
        if ($g.Name -eq $selName) { $it.Selected = $true }
    }
    $lvRam.EndUpdate()
}
$ramTimer = New-Object System.Windows.Forms.Timer; $ramTimer.Interval = 5000
$ramTimer.Add_Tick({ if ($tabs.SelectedTab -eq $tabRam) { Update-Ram } })
$chkAuto.Add_CheckedChanged({ if ($chkAuto.Checked) { $ramTimer.Start() } else { $ramTimer.Stop() } })
$btnRamRefresh.Add_Click({ Update-Ram })
$btnStartup.Add_Click({ Start-Process 'ms-settings:startupapps' })
$btnEnd.Add_Click({
    if ($lvRam.SelectedItems.Count -eq 0) { return }
    $name = $lvRam.SelectedItems[0].Text
    if ($critical -contains $name.ToLower()) {
        [System.Windows.Forms.MessageBox]::Show("$name is a core Windows process (grey rows). Ending it can crash or freeze Windows, so Disk Doctor will not do it.", 'Blocked', 'OK', 'Warning') | Out-Null; return
    }
    $r = [System.Windows.Forms.MessageBox]::Show("End all windows of '$name'? Unsaved work in it will be lost.", 'End program', 'YesNo', 'Question')
    if ($r -eq 'Yes') {
        Get-Process -Name $name -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500; Update-Ram
    }
})
$tabs.Add_SelectedIndexChanged({ if ($tabs.SelectedTab -eq $tabRam -and $lvRam.Items.Count -eq 0) { Update-Ram } })

# ---------- Clean up tab ----------
function Resolve-All([string[]]$patterns) {
    foreach ($p in $patterns) {
        if ($p -match '[\*\?]') { Resolve-Path -Path $p -ErrorAction SilentlyContinue | ForEach-Object { $_.ProviderPath } }
        elseif (Test-Path -LiteralPath $p) { $p }
    }
}
$la = $env:LOCALAPPDATA
$cleanItems = @(
    @{ Name = 'Your temporary files';            Check = $true;  Paths = @($env:TEMP); Pattern = '*'; Info = 'Leftovers from installers and apps.' },
    @{ Name = 'Windows temporary files';         Check = $true;  Paths = @("$env:windir\Temp"); Pattern = '*'; Info = 'Needs Administrator.' },
    @{ Name = 'Windows Update download cache';   Check = $true;  Paths = @("$env:windir\SoftwareDistribution\Download"); Pattern = '*'; Info = 'Already-installed update files. Needs Administrator.' },
    @{ Name = 'Delivery Optimization cache';     Check = $true;  Paths = @("$env:windir\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache"); Pattern = '*'; Info = 'Update pieces shared with other PCs. Needs Administrator.' },
    @{ Name = 'Crash dumps and error reports';   Check = $true;  Paths = @("$la\CrashDumps", "$env:windir\Minidump", "$env:windir\MEMORY.DMP", "$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue", "$la\Microsoft\Windows\WER"); Pattern = '*'; Info = 'Only useful for debugging crashes.' },
    @{ Name = 'Thumbnail cache';                 Check = $true;  Paths = @("$la\Microsoft\Windows\Explorer"); Pattern = 'thumbcache_*.db'; Info = 'Windows rebuilds picture previews when needed.' },
    @{ Name = 'Google Chrome cache';             Check = $false; Paths = @("$la\Google\Chrome\User Data\*\Cache", "$la\Google\Chrome\User Data\*\Code Cache", "$la\Google\Chrome\User Data\*\GPUCache"); Pattern = '*'; Info = 'Close Chrome first. Logins and history are NOT touched.' },
    @{ Name = 'Microsoft Edge cache';            Check = $false; Paths = @("$la\Microsoft\Edge\User Data\*\Cache", "$la\Microsoft\Edge\User Data\*\Code Cache", "$la\Microsoft\Edge\User Data\*\GPUCache"); Pattern = '*'; Info = 'Close Edge first. Logins and history are NOT touched.' },
    @{ Name = 'Recycle Bin (all drives)';        Check = $false; Paths = @('RECYCLEBIN'); Pattern = '*'; Info = 'Permanently empties the Recycle Bin.' }
)

$cBar = New-Bar
$btnAnalyze = New-Btn 'Check sizes'
$btnClean = New-Btn 'Clean selected'
$btnCleanMgr = New-Btn 'Windows Disk Cleanup'
$btnDism = New-Btn 'Windows component cleanup (WinSxS)'
$btnStorage = New-Btn 'Storage Sense settings'
$lblClean = New-Object System.Windows.Forms.Label; $lblClean.AutoSize = $true; $lblClean.Margin = New-Object System.Windows.Forms.Padding(12,9,3,3)
$lblClean.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
$cBar.Controls.AddRange(@($btnAnalyze, $btnClean, $btnCleanMgr, $btnDism, $btnStorage, $lblClean))
$lvClean = New-List @(@('What',280), @('Size',110), @('Details',520))
$lvClean.CheckBoxes = $true; $lvClean.Columns[1].TextAlign = 'Right'
$tabClean.Controls.Add($lvClean); $tabClean.Controls.Add($cBar); $lvClean.BringToFront()
foreach ($ci in $cleanItems) {
    $it = New-Object System.Windows.Forms.ListViewItem($ci.Name)
    [void]$it.SubItems.Add('-'); [void]$it.SubItems.Add($ci.Info)
    $it.Checked = $ci.Check; $it.Tag = $ci
    [void]$lvClean.Items.Add($it)
}

function Get-RecycleRoots { [System.IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady -and $_.DriveType -eq 'Fixed' } | ForEach-Object { Join-Path $_.Name '$Recycle.Bin' } }
function Measure-Item($ci) {
    if ($ci.Paths[0] -eq 'RECYCLEBIN') { $t = 0; foreach ($r in Get-RecycleRoots) { $t += [DiskTools]::Measure($r, '*') }; return $t }
    $t = 0; foreach ($p in (Resolve-All $ci.Paths)) { $t += [DiskTools]::Measure($p, $ci.Pattern) }; return $t
}

$btnAnalyze.Add_Click({
    $form.Cursor = 'WaitCursor'; $sum = 0
    foreach ($it in $lvClean.Items) {
        $status.Text = "Checking $($it.Text)..."; [System.Windows.Forms.Application]::DoEvents()
        $sz = Measure-Item $it.Tag; $it.SubItems[1].Text = (& $fmt $sz)
        if ($it.Checked) { $sum += $sz }
    }
    $lblClean.Text = "Selected items: about $(& $fmt $sum) can be freed"
    $status.Text = 'Sizes checked. Tick what you want and click Clean selected.'
    $form.Cursor = 'Default'
})

$btnClean.Add_Click({
    $chosen = @($lvClean.Items | Where-Object { $_.Checked })
    if ($chosen.Count -eq 0) { return }
    $r = [System.Windows.Forms.MessageBox]::Show("Clean these $($chosen.Count) items?`n`n" + (($chosen | ForEach-Object { '- ' + $_.Text }) -join "`n") + "`n`nFiles that are in use are skipped automatically.", 'Clean up', 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    $form.Cursor = 'WaitCursor'; $freed = 0
    foreach ($it in $chosen) {
        $status.Text = "Cleaning $($it.Text)..."; [System.Windows.Forms.Application]::DoEvents()
        $ci = $it.Tag
        if ($ci.Paths[0] -eq 'RECYCLEBIN') {
            $before = Measure-Item $ci
            try { Clear-RecycleBin -Force -ErrorAction SilentlyContinue } catch {}
            $freed += [Math]::Max(0, $before - (Measure-Item $ci))
        } else {
            foreach ($p in (Resolve-All $ci.Paths)) { $freed += [DiskTools]::Clean($p, $ci.Pattern) }
        }
        $it.SubItems[1].Text = (& $fmt (Measure-Item $ci))
    }
    $form.Cursor = 'Default'
    $lblClean.Text = "Freed $(& $fmt $freed)"
    $status.Text = "Clean up finished. Freed $(& $fmt $freed). Some files were in use and were skipped; they usually clear after a restart."
    $sel = $cmbDrive.SelectedIndex; Fill-Drives; if ($sel -ge 0 -and $sel -lt $cmbDrive.Items.Count) { $cmbDrive.SelectedIndex = $sel }
})
$btnCleanMgr.Add_Click({ Start-Process cleanmgr.exe })
$btnStorage.Add_Click({ Start-Process 'ms-settings:storagesense' })
$btnDism.Add_Click({
    $r = [System.Windows.Forms.MessageBox]::Show("This runs Windows' own cleanup of old component versions (WinSxS). It can take 5 to 20 minutes in a separate window and is safe. Continue?", 'Component cleanup', 'YesNo', 'Question')
    if ($r -eq 'Yes') { Start-Process cmd.exe -Verb RunAs -ArgumentList '/k Dism.exe /Online /Cleanup-Image /StartComponentCleanup' }
})

# ---------- Scheduled tasks tab ----------
# Lists every scheduled task, explains what it runs and when, and rates how risky it looks.
# The rating is a set of warning signs (unsigned program, runs from Temp/AppData, hidden PowerShell,
# downloads from the internet, hidden from Task Scheduler...). It is not an antivirus: use the
# Defender buttons to get a real malware verdict on a file.

$ddHome        = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Disk Doctor'
$taskBackupDir = Join-Path $ddHome 'Task backups'
$quarantineDir = Join-Path $ddHome 'Quarantine'
$taskCacheKey  = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache'

$tBar = New-Bar
$btnTaskScan     = New-Btn 'Scan scheduled tasks'
$chkHideMs = New-Object System.Windows.Forms.CheckBox; $chkHideMs.Text = 'Hide normal Microsoft tasks'; $chkHideMs.Checked = $true; $chkHideMs.AutoSize = $true; $chkHideMs.Margin = New-Object System.Windows.Forms.Padding(8,9,8,3)
$btnTaskToggle   = New-Btn 'Disable / Enable'
$btnTaskDel      = New-Btn 'Delete task'
$btnTaskDelQ     = New-Btn 'Delete task + quarantine its files'
$btnTaskFolder   = New-Btn 'Open program folder'
$btnTaskDefender = New-Btn 'Scan files with Defender'
$btnTaskVT       = New-Btn 'Look up on VirusTotal'
$btnTaskOffline  = New-Btn 'Deep scan (Defender Offline)'
$btnTaskRestore  = New-Btn 'Restore a deleted task...'
$btnTaskBackups  = New-Btn 'Backups / quarantine folder'
$btnTaskSched    = New-Btn 'Open Task Scheduler'
$lblTasks = New-Object System.Windows.Forms.Label; $lblTasks.AutoSize = $true; $lblTasks.Margin = New-Object System.Windows.Forms.Padding(12,9,3,3)
$lblTasks.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
$tBar.Controls.AddRange(@($btnTaskScan, $chkHideMs, $btnTaskToggle, $btnTaskDel, $btnTaskDelQ, $btnTaskFolder, $btnTaskDefender, $btnTaskVT, $btnTaskOffline, $btnTaskRestore, $btnTaskBackups, $btnTaskSched, $lblTasks))

$lvTasks = New-List @(@('Verdict',90), @('Task name',240), @('Folder',170), @('Status',70), @('Runs as',110), @('When it runs',220), @('Program',280), @('Signed by',170), @('Why',450))
$lvTasks.Dock = 'Fill'

$txtTask = New-Object System.Windows.Forms.TextBox
$txtTask.Multiline = $true; $txtTask.ReadOnly = $true; $txtTask.ScrollBars = 'Both'; $txtTask.WordWrap = $false
$txtTask.Dock = 'Bottom'; $txtTask.Height = 250; $txtTask.BackColor = [System.Drawing.Color]::White
$txtTask.Font = New-Object System.Drawing.Font('Consolas', 9.5)
$txtTask.Text = "Click 'Scan scheduled tasks', then click a task to see everything about it here.`r`n`r`nVerdicts:`r`n  Danger      - several strong malware signs. Scan it with Defender, then delete it.`r`n  Suspicious  - unusual for a normal program. Read the reasons before deciding.`r`n  Check       - minor issue, often a leftover from an uninstalled app.`r`n  OK          - signed program from a known publisher, nothing unusual.`r`n  Microsoft   - normal Windows task, signed by Microsoft (hidden by default)."

$taskSplit = New-Object System.Windows.Forms.Splitter; $taskSplit.Dock = 'Bottom'; $taskSplit.Height = 6

# Docking is applied from the last-added control to the first: bar on top, details at the bottom, list fills the rest.
$tabTasks.Controls.Add($lvTasks); $tabTasks.Controls.Add($taskSplit); $tabTasks.Controls.Add($txtTask); $tabTasks.Controls.Add($tBar)

$script:taskResults = $null
$script:sigCache = @{}

$lolbins = @('powershell.exe','pwsh.exe','cmd.exe','wscript.exe','cscript.exe','mshta.exe','rundll32.exe','regsvr32.exe','certutil.exe','bitsadmin.exe','msbuild.exe','installutil.exe','regasm.exe','regsvcs.exe','forfiles.exe','curl.exe','wmic.exe','conhost.exe','msiexec.exe','schtasks.exe')
$scriptExts = @('.vbs','.vbe','.js','.jse','.wsf','.wsh','.hta','.scr','.pif')
$fileInArgsRx = '(?i)([a-z]:\\[^"''<>|*?\r\n]+?\.(?:ps1|psm1|vbs|vbe|js|jse|wsf|hta|bat|cmd|exe|dll|scr|pif))(?=$|["''\s,;])'

function Get-Leaf([string]$p) { try { return [System.IO.Path]::GetFileName($p) } catch { return $p } }

function Get-RiskyPlace([string]$p) {
    if (-not $p) { return $null }
    $l = $p.ToLower()
    if ($l -match '\\\$recycle\.bin\\')                    { return 'the Recycle Bin' }
    if ($l -match '\\temp\\|\\tmp\\')                      { return 'a Temp folder' }
    if ($l -match '\\downloads\\')                         { return 'the Downloads folder' }
    if ($l -match '\\users\\public\\')                     { return 'the Public user folder' }
    if ($l -match '\\appdata\\roaming\\')                  { return 'AppData\Roaming' }
    if ($l -match '\\appdata\\')                           { return 'AppData' }
    if ($l -match '^[a-z]:\\perflogs\\')                   { return 'C:\PerfLogs' }
    if ($l -match '^[a-z]:\\programdata\\[^\\]+$')         { return 'the top of ProgramData' }
    if ($l -match '^[a-z]:\\users\\[^\\]+\\[^\\]+$')       { return 'the top of a user profile' }
    if ($l -match '^[a-z]:\\[^\\]+\.[a-z0-9]+$')           { return 'the top of a drive' }
    return $null
}

function Resolve-Program([string]$exe) {
    if ([string]::IsNullOrWhiteSpace($exe)) { return '' }
    $e = [Environment]::ExpandEnvironmentVariables($exe.Trim())
    if ($e.StartsWith('"')) { $i = $e.IndexOf('"', 1); if ($i -gt 0) { $e = $e.Substring(1, $i - 1) } else { $e = $e.Trim('"') } }
    try { if ([System.IO.Path]::IsPathRooted($e)) { return $e } } catch { return $e }
    foreach ($d in @("$env:windir\System32", $env:windir, "$env:windir\SysWOW64")) {
        try { $full = Join-Path $d $e; if (Test-Path -LiteralPath $full -PathType Leaf) { return $full } } catch {}
    }
    try { $c = Get-Command -Name $e -CommandType Application -ErrorAction Stop | Select-Object -First 1; if ($c) { return $c.Source } } catch {}
    return $e
}

function Get-SigInfo([string]$path) {
    if (-not $path) { return $null }
    $k = $path.ToLower()
    if ($script:sigCache.ContainsKey($k)) { return $script:sigCache[$k] }
    $r = [pscustomobject]@{ Exists = $false; Status = 'Missing'; Publisher = ''; IsMicrosoft = $false; Hash = '' }
    $exists = $false; try { $exists = Test-Path -LiteralPath $path -PathType Leaf } catch {}
    if ($exists) {
        $r.Exists = $true
        try {
            $s = Get-AuthenticodeSignature -LiteralPath $path -ErrorAction Stop
            $r.Status = [string]$s.Status
            if ($s.SignerCertificate) {
                $subj = $s.SignerCertificate.Subject
                if ($subj -match 'O="?([^",]+)') { $r.Publisher = $matches[1] }
                elseif ($subj -match 'CN="?([^",]+)') { $r.Publisher = $matches[1] }
                else { $r.Publisher = $subj }
                $r.IsMicrosoft = ($r.Status -eq 'Valid' -and $subj -match 'O=Microsoft Corporation')
            }
        } catch { $r.Status = 'UnknownError' }
    }
    $script:sigCache[$k] = $r
    return $r
}

function Get-ComHandler([string]$clsid) {
    # A copy of the class under HKCU wins over HKLM - malware uses that to hijack Windows tasks.
    foreach ($root in @('HKCU:\Software\Classes\CLSID', 'HKLM:\SOFTWARE\Classes\CLSID')) {
        foreach ($sub in @('InprocServer32', 'LocalServer32')) {
            try {
                $v = (Get-Item -LiteralPath "$root\$clsid\$sub" -ErrorAction Stop).GetValue('')
                if ($v) { return [pscustomobject]@{ File = (Resolve-Program $v); FromUser = ($root -like 'HKCU*') } }
            } catch {}
        }
    }
    return $null
}

function Format-Span([TimeSpan]$ts) {
    if ($ts.TotalDays -ge 1)  { return ('{0:0.#} day(s)' -f $ts.TotalDays) }
    if ($ts.TotalHours -ge 1) { return ('{0:0.#} hour(s)' -f $ts.TotalHours) }
    return ('{0:0} minute(s)' -f $ts.TotalMinutes)
}

function Get-TriggerText($task) {
    $out = New-Object System.Collections.Generic.List[string]
    $dayNames = @('Sun','Mon','Tue','Wed','Thu','Fri','Sat')
    foreach ($tr in @($task.Triggers)) {
        if ($tr -eq $null) { continue }
        $time = ''; $when = $null
        if ($tr.StartBoundary) { try { $when = [datetime]$tr.StartBoundary; $time = $when.ToString('HH:mm') } catch {} }
        switch ($tr.CimClass.CimClassName) {
            'MSFT_TaskLogonTrigger'  { $s = if ($tr.UserId) { "At log on of $($tr.UserId)" } else { 'At log on of any user' } }
            'MSFT_TaskBootTrigger'   { $s = 'At PC startup' }
            'MSFT_TaskDailyTrigger'  { $s = if ($tr.DaysInterval -gt 1) { "Every $($tr.DaysInterval) days at $time" } else { "Daily at $time" } }
            'MSFT_TaskWeeklyTrigger' {
                $d = @(); for ($i = 0; $i -lt 7; $i++) { if ([int]$tr.DaysOfWeek -band (1 -shl $i)) { $d += $dayNames[$i] } }
                $s = "Weekly ($($d -join ',')) at $time"
            }
            'MSFT_TaskTimeTrigger'   { $s = if ($when) { 'From ' + $when.ToString('dd-MMM-yyyy HH:mm') } else { 'At a set time' } }
            'MSFT_TaskIdleTrigger'   { $s = 'When the PC is idle' }
            'MSFT_TaskEventTrigger'  { $s = 'When a Windows event happens' }
            'MSFT_TaskSessionStateChangeTrigger' { $s = 'On lock / unlock / remote connect' }
            'MSFT_TaskRegistrationTrigger' { $s = 'When the task is created or changed' }
            default { $s = 'Custom schedule (e.g. monthly)' }
        }
        if ($tr.Repetition -and $tr.Repetition.Interval) {
            try { $s += ', repeats every ' + (Format-Span ([System.Xml.XmlConvert]::ToTimeSpan($tr.Repetition.Interval))) } catch {}
        }
        if ($tr.Enabled -eq $false) { $s += ' (trigger off)' }
        $out.Add($s)
    }
    if ($out.Count -eq 0) { return 'No schedule - only runs when an app or person starts it' }
    return ($out -join '; ')
}

function Get-RunAs($task) {
    $p = $task.Principal
    $u = [string]$p.UserId
    if (-not $u) { $u = if ($p.GroupId) { "Group: $($p.GroupId)" } else { 'Logged-on user' } }
    switch -Regex ($u) {
        '^(S-1-5-18|SYSTEM|NT AUTHORITY\\SYSTEM)$'                 { $u = 'SYSTEM'; break }
        '^(S-1-5-19|LOCAL ?SERVICE|NT AUTHORITY\\LOCAL ?SERVICE)$' { $u = 'LOCAL SERVICE'; break }
        '^(S-1-5-20|NETWORK ?SERVICE|NT AUTHORITY\\NETWORK ?SERVICE)$' { $u = 'NETWORK SERVICE'; break }
        '^S-1-' { try { $u = (New-Object System.Security.Principal.SecurityIdentifier $u).Translate([System.Security.Principal.NTAccount]).Value } catch {} }
    }
    return $u
}

function Add-Reason($rep, [int]$points, [string]$text) {
    $rep.Score += $points
    if (-not $rep.Reasons.Contains($text)) { $rep.Reasons.Add($text) }
}

function Set-Verdict($rep) {
    $progsWithSig = @($rep.Progs | Where-Object { $_.Sig })
    $allMs = ($rep.Progs.Count -gt 0) -and ($progsWithSig.Count -eq $rep.Progs.Count) -and (-not ($rep.Progs | Where-Object { -not $_.Sig.IsMicrosoft }))
    if     ($rep.Score -ge 60) { $rep.Verdict = 'Danger' }
    elseif ($rep.Score -ge 30) { $rep.Verdict = 'Suspicious' }
    elseif ($rep.Score -ge 15) { $rep.Verdict = 'Check' }
    elseif ($allMs)            { $rep.Verdict = 'Microsoft' }
    else                       { $rep.Verdict = 'OK' }
}

function Test-CommandLine($rep, $prog) {
    $name = (Get-Leaf $prog.File).ToLower()
    $a = [string]$prog.Args
    $isHost = $lolbins -contains $name
    if ($isHost -and -not $rep.InMsFolder) { Add-Reason $rep 10 "Uses $name to run a script or command (common for both admin scripts and malware)" }
    if ($isHost -and $a -match '(?i)(^|\s)[-/](e|ec|en|enc|enco|encod|encodedcommand)\s+[A-Za-z0-9+/=]{16,}') { Add-Reason $rep 50 'Contains a hidden (Base64-encoded) PowerShell command' }
    if ($a -match '(?i)frombase64string')                    { Add-Reason $rep 30 'Decodes hidden Base64 data when it runs' }
    if ($a -match '(?i)downloadstring|downloadfile|downloaddata|net\.webclient|invoke-webrequest|\biwr\b|invoke-restmethod|\birm\b|start-bitstransfer|bitsadmin.*/transfer|urlcache|\bcurl(\.exe)?\s|\bwget\s') { Add-Reason $rep 40 'Downloads something from the internet every time it runs' }
    if ($a -match '(?i)\biex\b|invoke-expression')           { Add-Reason $rep 30 'Runs code built on the fly (Invoke-Expression)' }
    if ($a -match '(?i)https?://') {
        if ($name -eq 'mshta.exe') { Add-Reason $rep 50 'mshta.exe runs a web page as a program (classic malware trick)' }
        elseif ($isHost)           { Add-Reason $rep 20 'Passes a web address to a script host' }
    }
    if ($a -match '(?i)(^|\s)[-/]w(in(dow(style)?)?)?\s+(h(id(den)?)?|1)\b') { Add-Reason $rep 15 'Hides its window so you do not see it run' }
    if ($a -match '(?i)(^|\s)[-/](ep|ex|exec|executionpolicy)\s+bypass')     { Add-Reason $rep 10 'Switches off PowerShell script safety (ExecutionPolicy Bypass)' }
    if ($name -eq 'regsvr32.exe' -and $a -match '(?i)/i:|scrobj')            { Add-Reason $rep 50 'regsvr32 loading a remote script (known "Squiblydoo" malware trick)' }
    if ($name -eq 'rundll32.exe' -and $a -match '(?i)javascript:|vbscript:') { Add-Reason $rep 50 'rundll32 running script code (known malware trick)' }

    foreach ($m in [regex]::Matches($a, $fileInArgsRx)) {
        $f = $m.Groups[1].Value
        $leaf = Get-Leaf $f
        $ext = [System.IO.Path]::GetExtension($f).ToLower()
        $place = Get-RiskyPlace $f
        $sig = Get-SigInfo $f
        if (-not $sig.Exists) { Add-Reason $rep 5 "File in the command is missing: $f"; continue }
        if ($sig.IsMicrosoft) { continue }
        if ($rep.Files -notcontains $f) { $rep.Files.Add($f) }
        if ($scriptExts -contains $ext) { Add-Reason $rep 10 "Runs a $ext script (old script type often used by malware): $leaf" }
        if ($place) {
            if ($sig.Status -eq 'Valid') { Add-Reason $rep 5 "Uses $leaf from $place (signed by $($sig.Publisher))" }
            else                         { Add-Reason $rep 25 "Runs $leaf stored in $place" }
        }
        if (($ext -eq '.exe' -or $ext -eq '.dll') -and $sig.Status -ne 'Valid') { Add-Reason $rep 20 "Loads an unsigned program: $leaf" }
    }
}

function Get-TaskReport($task) {
    $rep = [pscustomobject]@{
        Name = $task.TaskName; Folder = $task.TaskPath; FullPath = ($task.TaskPath + $task.TaskName)
        Verdict = 'OK'; Score = 0; Reasons = (New-Object System.Collections.Generic.List[string])
        State = [string]$task.State; RunAs = (Get-RunAs $task); Highest = ([string]$task.Principal.RunLevel -eq 'Highest')
        Triggers = (Get-TriggerText $task); Progs = (New-Object System.Collections.Generic.List[object])
        Files = (New-Object System.Collections.Generic.List[string])
        Description = [string]$task.Description; Author = [string]$task.Author; Date = [string]$task.Date
        InMsFolder = ($task.TaskPath -like '\Microsoft\*'); IsHidden = $false; Id = ''; HiddenSetting = [bool]$task.Settings.Hidden
    }

    foreach ($a in @($task.Actions)) {
        if ($a -eq $null) { continue }
        switch ($a.CimClass.CimClassName) {
            'MSFT_TaskExecAction' {
                $file = Resolve-Program $a.Execute
                $argx = [Environment]::ExpandEnvironmentVariables([string]$a.Arguments)
                $rep.Progs.Add([pscustomobject]@{ Kind = 'Program'; Command = ('{0} {1}' -f $a.Execute, $a.Arguments).Trim(); File = $file; Args = $argx; WorkDir = [string]$a.WorkingDirectory; Sig = (Get-SigInfo $file); ComUser = $false })
            }
            'MSFT_TaskComHandlerAction' {
                $com = Get-ComHandler $a.ClassId
                $file = if ($com) { $com.File } else { '' }
                $rep.Progs.Add([pscustomobject]@{ Kind = 'COM handler'; Command = ("COM class $($a.ClassId) $($a.Data)").Trim(); File = $file; Args = [string]$a.Data; WorkDir = ''; Sig = $(if ($file) { Get-SigInfo $file } else { $null }); ComUser = ($com -and $com.FromUser) })
            }
            default {
                $rep.Progs.Add([pscustomobject]@{ Kind = 'Other'; Command = $a.CimClass.CimClassName; File = ''; Args = ''; WorkDir = ''; Sig = $null; ComUser = $false })
            }
        }
    }

    foreach ($p in $rep.Progs) {
        if ($p.Kind -eq 'COM handler' -and -not $p.File) { Add-Reason $rep 5 'COM handler is not registered any more (leftover)'; continue }
        if ($p.ComUser) { Add-Reason $rep 50 'Its COM handler is redirected under your user account (known "COM hijack" trick)' }
        $sig = $p.Sig
        if ($sig) {
            $leaf = Get-Leaf $p.File
            if (-not $sig.Exists) {
                Add-Reason $rep 15 "Program not found: $($p.File) (leftover from an uninstalled app, or removed malware)"
            } else {
                if (-not $sig.IsMicrosoft -and $rep.Files -notcontains $p.File) { $rep.Files.Add($p.File) }
                switch ($sig.Status) {
                    'Valid'        { }
                    'NotSigned'    { Add-Reason $rep 25 "Program is not digitally signed: $leaf" }
                    'HashMismatch' { Add-Reason $rep 60 "Signature is broken - $leaf was changed after it was signed" }
                    default        { Add-Reason $rep 30 "Signature is not trusted ($($sig.Status)): $leaf" }
                }
                $place = Get-RiskyPlace $p.File
                if ($place) {
                    if ($sig.Status -eq 'Valid') { Add-Reason $rep 5 "Runs from $place (normal for some apps like Teams or OneDrive; signed by $($sig.Publisher))" }
                    else                         { Add-Reason $rep 25 "Unsigned program runs from $place" }
                }
                if ($scriptExts -contains ([System.IO.Path]::GetExtension($p.File).ToLower())) { Add-Reason $rep 15 "Task runs a script file directly: $leaf" }
                if ($rep.InMsFolder -and $sig.Status -eq 'Valid' -and -not $sig.IsMicrosoft) { Add-Reason $rep 20 "Sits in the Microsoft task folder, but the program is signed by '$($sig.Publisher)', not Microsoft" }
            }
        }
        Test-CommandLine $rep $p
    }

    $allMs = ($rep.Progs.Count -gt 0) -and -not ($rep.Progs | Where-Object { -not ($_.Sig -and $_.Sig.IsMicrosoft) })
    if (-not $rep.InMsFolder -and -not $allMs -and $rep.Name -match '(?i)microsoft|windows|defender|svchost') {
        Add-Reason $rep 20 'Name looks like a Windows task, but its program is not from Microsoft'
    }
    if ($rep.HiddenSetting -and -not $rep.InMsFolder) { Add-Reason $rep 5 'Marked "hidden" in Task Scheduler' }
    if (($rep.RunAs -eq 'SYSTEM' -or $rep.Highest) -and $rep.Score -ge 25) { Add-Reason $rep 15 'Runs with full administrator / SYSTEM rights' }

    Set-Verdict $rep
    return $rep
}

# Tasks whose security entry (SD) was deleted from the registry do not show up in Task Scheduler or
# Get-ScheduledTask, but still run. This is a known malware trick (e.g. "Tarrask").
function Get-HiddenTaskReports {
    $list = New-Object System.Collections.Generic.List[object]
    if (-not $isAdmin) { return $list }
    $keys = @(); try { $keys = @(Get-ChildItem -LiteralPath "$taskCacheKey\Tree" -Recurse -ErrorAction SilentlyContinue) } catch {}
    foreach ($k in $keys) {
        try {
            $id = $k.GetValue('Id'); if (-not $id) { continue }
            if ($k.GetValueNames() -contains 'SD') { continue }
            $rel = $k.Name.Substring($k.Name.IndexOf('\TaskCache\Tree') + 15)
            $cut = $rel.LastIndexOf('\')
            $rep = [pscustomobject]@{
                Name = $rel.Substring($cut + 1); Folder = $rel.Substring(0, $cut + 1); FullPath = $rel
                Verdict = 'Danger'; Score = 100; Reasons = (New-Object System.Collections.Generic.List[string])
                State = 'Hidden'; RunAs = '?'; Highest = $false; Triggers = '?'
                Progs = (New-Object System.Collections.Generic.List[object]); Files = (New-Object System.Collections.Generic.List[string])
                Description = ''; Author = ''; Date = ''; InMsFolder = ($rel -like '\Microsoft\*'); IsHidden = $true; Id = [string]$id; HiddenSetting = $true
            }
            $rep.Reasons.Add('HIDDEN from Task Scheduler: its security entry was removed from the registry so it cannot be seen, but it still runs. This is a known malware trick.')
            $xmlFile = Join-Path "$env:windir\System32\Tasks" $rel.TrimStart('\')
            if (Test-Path -LiteralPath $xmlFile) {
                try {
                    $x = [xml](Get-Content -LiteralPath $xmlFile -Raw)
                    $rep.Author = [string]$x.Task.RegistrationInfo.Author
                    $rep.Description = [string]$x.Task.RegistrationInfo.Description
                    foreach ($e in @($x.Task.Actions.Exec)) {
                        if (-not $e) { continue }
                        $file = Resolve-Program ([string]$e.Command)
                        $argx = [Environment]::ExpandEnvironmentVariables([string]$e.Arguments)
                        $rep.Progs.Add([pscustomobject]@{ Kind = 'Program'; Command = ('{0} {1}' -f $e.Command, $e.Arguments).Trim(); File = $file; Args = $argx; WorkDir = ''; Sig = (Get-SigInfo $file); ComUser = $false })
                        if ($file -and -not (Get-SigInfo $file).IsMicrosoft -and (Get-SigInfo $file).Exists) { $rep.Files.Add($file) }
                        Test-CommandLine $rep $rep.Progs[$rep.Progs.Count - 1]
                    }
                } catch {}
            } else {
                $rep.Reasons.Add('Its task file in C:\Windows\System32\Tasks was also removed, so the command cannot be read.')
            }
            $list.Add($rep)
        } catch {}
    }
    return $list
}

function Get-ProgramSummary($rep) {
    $parts = @()
    foreach ($p in $rep.Progs) {
        if ($p.File) { $s = Get-Leaf $p.File } else { $s = $p.Command }
        if ($p.Kind -eq 'Program' -and $p.Args) { $s += ' ' + $p.Args }
        $parts += $s
    }
    $t = $parts -join '  |  '
    if ($t.Length -gt 160) { $t = $t.Substring(0, 157) + '...' }
    return $t
}

function Get-PublisherSummary($rep) {
    $pubs = @()
    foreach ($p in $rep.Progs) {
        if (-not $p.Sig) { continue }
        if (-not $p.Sig.Exists) { $v = '(file missing)' }
        elseif ($p.Sig.Status -eq 'Valid') { $v = $p.Sig.Publisher }
        elseif ($p.Sig.Status -eq 'NotSigned') { $v = 'NOT SIGNED' }
        else { $v = "BAD SIGNATURE ($($p.Sig.Status))" }
        if ($pubs -notcontains $v) { $pubs += $v }
    }
    return ($pubs -join ', ')
}

$verdictColor = @{
    'Danger'     = [System.Drawing.Color]::FromArgb(255, 199, 199)
    'Suspicious' = [System.Drawing.Color]::FromArgb(255, 224, 178)
    'Check'      = [System.Drawing.Color]::FromArgb(255, 249, 196)
}

function Show-Tasks {
    $lvTasks.BeginUpdate(); $lvTasks.Items.Clear()
    if ($script:taskResults) {
        $sorted = $script:taskResults | Sort-Object @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'FullPath'; Descending = $false }
        foreach ($r in $sorted) {
            if ($chkHideMs.Checked -and $r.Verdict -eq 'Microsoft') { continue }
            $it = New-Object System.Windows.Forms.ListViewItem($r.Verdict)
            [void]$it.SubItems.Add($r.Name)
            [void]$it.SubItems.Add($r.Folder)
            [void]$it.SubItems.Add($r.State)
            [void]$it.SubItems.Add($r.RunAs + $(if ($r.Highest) { ' (admin)' } else { '' }))
            [void]$it.SubItems.Add($r.Triggers)
            [void]$it.SubItems.Add((Get-ProgramSummary $r))
            [void]$it.SubItems.Add((Get-PublisherSummary $r))
            [void]$it.SubItems.Add(($r.Reasons -join ' / '))
            if ($verdictColor.ContainsKey($r.Verdict)) { $it.BackColor = $verdictColor[$r.Verdict] }
            if ($r.Verdict -eq 'Microsoft') { $it.ForeColor = [System.Drawing.Color]::Gray }
            if ($r.Verdict -eq 'Danger') { $it.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold) }
            $it.Tag = $r
            [void]$lvTasks.Items.Add($it)
        }
        $c = @{}; foreach ($r in $script:taskResults) { $c[$r.Verdict] = 1 + [int]$c[$r.Verdict] }
        $lblTasks.Text = "{0} tasks:  {1} danger, {2} suspicious, {3} to check, {4} OK, {5} Microsoft" -f $script:taskResults.Count, [int]$c['Danger'], [int]$c['Suspicious'], [int]$c['Check'], [int]$c['OK'], [int]$c['Microsoft']
    }
    $lvTasks.EndUpdate()
}

function Format-TaskResult($code) {
    if ($code -eq $null) { return '' }
    switch ([long]$code) {
        0          { return '0 (finished OK)' }
        1          { return '1 (the program reported an error)' }
        267008     { return 'Ready' }
        267009     { return 'Running now' }
        267010     { return 'Disabled' }
        267011     { return 'Has never run' }
        267014     { return 'Stopped by a user' }
        2147750687 { return 'An instance was already running' }
        default    { return ('0x{0:X8}' -f [long]$code) }
    }
}

function Show-TaskDetails($r) {
    $L = New-Object System.Collections.Generic.List[string]
    $L.Add("VERDICT: $($r.Verdict)   (risk score $($r.Score))")
    if ($r.Reasons.Count) { foreach ($x in $r.Reasons) { $L.Add("  ! $x") } } else { $L.Add('  No warning signs found.') }
    $L.Add('')
    $L.Add('--- THE TASK ---')
    $L.Add("Name:              $($r.Name)")
    $L.Add("Folder:            $($r.Folder)   (as shown in Task Scheduler)")
    if ($r.Description) { $L.Add("Description:       $($r.Description)") }
    if ($r.Author)      { $L.Add("Author:            $($r.Author)") }
    if ($r.Date)        { $L.Add("Created:           $($r.Date)") }
    $L.Add("Status:            $($r.State)")
    $L.Add("Runs as:           $($r.RunAs)$(if ($r.Highest) { '  (with highest / admin rights)' })")
    $L.Add("When it runs:      $($r.Triggers)")
    if (-not $r.IsHidden) {
        try {
            $info = Get-ScheduledTaskInfo -TaskName $r.Name -TaskPath $r.Folder -ErrorAction Stop
            $last = if ($info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $info.LastRunTime.ToString('dd-MMM-yyyy HH:mm') } else { 'never' }
            $next = if ($info.NextRunTime -and $info.NextRunTime.Year -gt 2000) { $info.NextRunTime.ToString('dd-MMM-yyyy HH:mm') } else { 'not scheduled' }
            $L.Add("Last run:          $last   result: $(Format-TaskResult $info.LastTaskResult)")
            $L.Add("Next run:          $next")
        } catch {}
    }
    $L.Add('')
    $L.Add('--- WHAT IT RUNS ---')
    if ($r.Progs.Count -eq 0) { $L.Add('  (could not read the actions)') }
    foreach ($p in $r.Progs) {
        $L.Add("[$($p.Kind)]  $($p.Command)")
        if ($p.WorkDir) { $L.Add("   Start in:     $($p.WorkDir)") }
        if ($p.File) {
            $L.Add("   File:         $($p.File)")
            $s = $p.Sig
            if ($s -and $s.Exists) {
                try { $fi = Get-Item -LiteralPath $p.File -Force -ErrorAction Stop; $L.Add("   Size:         $(& $fmt $fi.Length)   modified $($fi.LastWriteTime.ToString('dd-MMM-yyyy HH:mm'))   created $($fi.CreationTime.ToString('dd-MMM-yyyy HH:mm'))") } catch {}
                $L.Add("   Signature:    $($s.Status)$(if ($s.Publisher) { ' - signed by ' + $s.Publisher })")
                if (-not $s.Hash) { try { $s.Hash = (Get-FileHash -LiteralPath $p.File -Algorithm SHA256 -ErrorAction Stop).Hash } catch {} }
                if ($s.Hash) { $L.Add("   SHA256:       $($s.Hash)") }
            } elseif ($s) { $L.Add('   File exists:  NO') }
        }
    }
    $extra = @($r.Files | Where-Object { $f = $_; -not ($r.Progs | Where-Object { $_.File -eq $f }) })
    if ($extra.Count) {
        $L.Add('')
        $L.Add('Files named inside the command (scripts / DLLs):')
        foreach ($f in $extra) {
            $s = Get-SigInfo $f
            $L.Add("   $f")
            if ($s.Exists) {
                if (-not $s.Hash) { try { $s.Hash = (Get-FileHash -LiteralPath $f -Algorithm SHA256 -ErrorAction Stop).Hash } catch {} }
                $L.Add("      Signature: $($s.Status)$(if ($s.Publisher) { ' - ' + $s.Publisher })   SHA256: $($s.Hash)")
            } else { $L.Add('      (file missing)') }
        }
    }
    $L.Add('')
    $L.Add('--- WHERE THE TASK IS STORED ---')
    $L.Add("Task file:         $env:windir\System32\Tasks$($r.FullPath)")
    $L.Add("Registry:          HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree$($r.FullPath)")
    if ($r.IsHidden) { $L.Add("Registry (task):   HKLM\...\TaskCache\Tasks\$($r.Id)") }
    $txtTask.Text = ($L -join "`r`n")
}

function Get-SelectedTask {
    if ($lvTasks.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('Click a task in the list first.', 'Scheduled tasks', 'OK', 'Information') | Out-Null
        return $null
    }
    return $lvTasks.SelectedItems[0].Tag
}

function Get-ExistingFiles($r) { return @($r.Files | Where-Object { try { Test-Path -LiteralPath $_ -PathType Leaf } catch { $false } }) }

function Save-TaskBackup($r) {
    New-Item -ItemType Directory -Force -Path $taskBackupDir | Out-Null
    $safe = ($r.FullPath.Trim('\') -replace '[\\/:*?"<>|]', '_')
    $bk = Join-Path $taskBackupDir ("{0}-{1}.xml" -f $safe, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    if ($r.IsHidden) {
        $src = Join-Path "$env:windir\System32\Tasks" $r.FullPath.TrimStart('\')
        if (-not (Test-Path -LiteralPath $src)) { return $null }
        Copy-Item -LiteralPath $src -Destination $bk -Force -ErrorAction Stop
    } else {
        $xml = Export-ScheduledTask -TaskName $r.Name -TaskPath $r.Folder -ErrorAction Stop
        Set-Content -LiteralPath $bk -Value $xml -Encoding Unicode -ErrorAction Stop
    }
    return $bk
}

function Move-ToQuarantine([string]$file) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return "Not found (already gone): $file" }
    $why = Test-Unsafe $file
    if ($why) { return "Kept $file - $why" }
    $sig = Get-SigInfo $file
    if ($sig.IsMicrosoft) { return "Kept $file - it is a Windows program signed by Microsoft." }
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { try { $_.Path -eq $file } catch { $false } })
    if ($procs.Count) {
        $a = [System.Windows.Forms.MessageBox]::Show("$(Get-Leaf $file) is running right now ($($procs.Count) process). Stop it so it can be quarantined?", 'Program is running', 'YesNo', 'Warning')
        if ($a -eq 'Yes') { $procs | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 700 }
    }
    try {
        New-Item -ItemType Directory -Force -Path $quarantineDir | Out-Null
        $dest = Join-Path $quarantineDir ("{0}-{1}.quarantined" -f (Get-Leaf $file), (Get-Date -Format 'yyyyMMdd-HHmmss'))
        Move-Item -LiteralPath $file -Destination $dest -Force -ErrorAction Stop
        Set-Content -LiteralPath "$dest.txt" -Value "Original location: $file`r`nQuarantined: $(Get-Date)`r`nTo restore, move it back and remove the .quarantined ending." -ErrorAction SilentlyContinue
        return "Quarantined $file"
    } catch {
        return "Could not move $file - $($_.Exception.Message)"
    }
}

function Remove-HiddenTask($r) {
    $errs = @()
    $paths = @("$taskCacheKey\Tree$($r.FullPath)")
    foreach ($sub in @('Tasks','Plain','Logon','Boot','Maintenance')) { $paths += "$taskCacheKey\$sub\$($r.Id)" }
    foreach ($p in $paths) {
        if (Test-Path -LiteralPath $p) { try { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop } catch { $errs += "$p`n   $($_.Exception.Message)" } }
    }
    $f = Join-Path "$env:windir\System32\Tasks" $r.FullPath.TrimStart('\')
    if (Test-Path -LiteralPath $f) { try { Remove-Item -LiteralPath $f -Force -ErrorAction Stop } catch { $errs += "$f`n   $($_.Exception.Message)" } }
    return $errs
}

function Remove-SelectedTask([bool]$quarantine) {
    $r = Get-SelectedTask; if (-not $r) { return }
    if ($r.Verdict -eq 'Microsoft') {
        [System.Windows.Forms.MessageBox]::Show("'$($r.Name)' is a normal Windows task and its program is signed by Microsoft. Disk Doctor will not delete it.`n`nIf you really do not want it, use Disable instead (easy to undo).", 'Blocked', 'OK', 'Warning') | Out-Null
        return
    }
    if (-not $isAdmin) {
        $a = [System.Windows.Forms.MessageBox]::Show("Disk Doctor is not running as Administrator, so most tasks cannot be deleted.`n`nTry anyway?", 'Not Administrator', 'YesNo', 'Warning')
        if ($a -ne 'Yes') { return }
    }
    $files = Get-ExistingFiles $r
    $msg = "Delete this scheduled task?`n`n$($r.FullPath)`nVerdict: $($r.Verdict)`n"
    foreach ($p in $r.Progs) { $msg += "Runs: $($p.Command)`n" }
    if ($r.InMsFolder) { $msg += "`nWARNING: this task is inside the Microsoft folder. Only delete it if the reasons above convince you it is malware.`n" }
    if ($quarantine) {
        if ($files.Count) { $msg += "`nThese files will be moved to quarantine (they stop working, and can be put back):`n" + (($files | ForEach-Object { "  $_" }) -join "`n") + "`n" }
        else { $msg += "`nNo program files to quarantine (missing, or Windows' own programs).`n" }
    }
    $msg += "`nA backup of the task is saved first, so you can restore it."
    if ([System.Windows.Forms.MessageBox]::Show($msg, 'Delete scheduled task', 'YesNo', 'Warning') -ne 'Yes') { return }

    $bk = $null
    try { $bk = Save-TaskBackup $r } catch {}
    if (-not $bk) {
        if ([System.Windows.Forms.MessageBox]::Show('Could not save a backup of this task. Delete it anyway?', 'No backup', 'YesNo', 'Warning') -ne 'Yes') { return }
    }

    if ($r.IsHidden) {
        $errs = @(Remove-HiddenTask $r)
        if ($errs.Count) {
            [System.Windows.Forms.MessageBox]::Show("Some parts of the hidden task could not be removed:`n`n$($errs -join "`n")`n`nWindows only lets the SYSTEM account change these. Run 'Deep scan (Defender Offline)' - it removes this kind of malware before Windows starts.", 'Partly removed', 'OK', 'Warning') | Out-Null
        }
    } else {
        try { Stop-ScheduledTask -TaskName $r.Name -TaskPath $r.Folder -ErrorAction SilentlyContinue } catch {}
        try {
            Unregister-ScheduledTask -TaskName $r.Name -TaskPath $r.Folder -Confirm:$false -ErrorAction Stop
        } catch {
            [System.Windows.Forms.MessageBox]::Show("Could not delete the task:`n$($_.Exception.Message)`n`nIf it says access is denied even as Administrator, Windows is protecting it (normal for some Windows tasks) or malware is protecting itself. For malware, run 'Deep scan (Defender Offline)'.", 'Error', 'OK', 'Error') | Out-Null
            return
        }
    }

    $report = @("Task deleted: $($r.FullPath)")
    if ($bk) { $report += "Backup: $bk" }
    if ($quarantine) { foreach ($f in $files) { $report += (Move-ToQuarantine $f) } }
    [void]$script:taskResults.Remove($r)
    Show-Tasks
    $txtTask.Text = ($report -join "`r`n")
    $status.Text = "Deleted task $($r.Name)."
}

$onTaskScan = {
    $form.Cursor = 'WaitCursor'; $btnTaskScan.Enabled = $false
    try {
        $script:sigCache = @{}
        $status.Text = 'Reading scheduled tasks...'; [System.Windows.Forms.Application]::DoEvents()
        $all = @(Get-ScheduledTask -ErrorAction SilentlyContinue)
        $list = New-Object System.Collections.Generic.List[object]
        $i = 0
        foreach ($t in $all) {
            $i++
            if ($i % 3 -eq 0) { $status.Text = "Checking task $i of $($all.Count): $($t.TaskPath)$($t.TaskName)"; [System.Windows.Forms.Application]::DoEvents() }
            try { $list.Add((Get-TaskReport $t)) } catch {}
        }
        $status.Text = 'Looking for tasks hidden from Task Scheduler...'; [System.Windows.Forms.Application]::DoEvents()
        foreach ($h in (Get-HiddenTaskReports)) { $list.Add($h) }
        $script:taskResults = $list
        Show-Tasks
        $bad = @($list | Where-Object { $_.Verdict -eq 'Danger' -or $_.Verdict -eq 'Suspicious' }).Count
        $status.Text = "Scheduled tasks checked: $($list.Count). $(if ($bad) { "$bad need your attention (red / orange rows)." } else { 'Nothing dangerous found.' })$(if (-not $isAdmin) { ' Not Administrator: some tasks and the hidden-task check were skipped.' })"
    } finally {
        $form.Cursor = 'Default'; $btnTaskScan.Enabled = $true
    }
}
$btnTaskScan.Add_Click($onTaskScan)

$chkHideMs.Add_CheckedChanged({ Show-Tasks })
$lvTasks.Add_SelectedIndexChanged({ if ($lvTasks.SelectedItems.Count -gt 0) { Show-TaskDetails $lvTasks.SelectedItems[0].Tag } })

$onTaskToggle = {
    $r = Get-SelectedTask; if (-not $r) { return }
    if ($r.IsHidden) { [System.Windows.Forms.MessageBox]::Show('Hidden tasks cannot be disabled through Task Scheduler. Use Delete task, or Deep scan (Defender Offline).', 'Hidden task', 'OK', 'Information') | Out-Null; return }
    try {
        if ($r.State -eq 'Disabled') {
            Enable-ScheduledTask -TaskName $r.Name -TaskPath $r.Folder -ErrorAction Stop | Out-Null; $r.State = 'Ready'
        } else {
            if ($r.Verdict -eq 'Microsoft') {
                if ([System.Windows.Forms.MessageBox]::Show("This is a normal Windows task. Disabling it can stop a Windows feature from working (you can enable it again here). Continue?", 'Disable Windows task', 'YesNo', 'Warning') -ne 'Yes') { return }
            }
            Disable-ScheduledTask -TaskName $r.Name -TaskPath $r.Folder -ErrorAction Stop | Out-Null; $r.State = 'Disabled'
        }
        $lvTasks.SelectedItems[0].SubItems[3].Text = $r.State
        $status.Text = "$($r.Name) is now $($r.State)."
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not change the task:`n$($_.Exception.Message)", 'Error', 'OK', 'Error') | Out-Null
    }
}
$btnTaskToggle.Add_Click($onTaskToggle)

$btnTaskDel.Add_Click({ Remove-SelectedTask $false })
$btnTaskDelQ.Add_Click({ Remove-SelectedTask $true })

$onTaskFolder = {
    $r = Get-SelectedTask; if (-not $r) { return }
    $f = @(Get-ExistingFiles $r) + @($r.Progs | Where-Object { $_.Sig -and $_.Sig.Exists } | ForEach-Object { $_.File }) | Select-Object -First 1
    if ($f) { Start-Process explorer.exe "/select,`"$f`"" } else { [System.Windows.Forms.MessageBox]::Show('The program file for this task does not exist.', 'Not found', 'OK', 'Information') | Out-Null }
}
$btnTaskFolder.Add_Click($onTaskFolder)

$onTaskDefender = {
    $r = Get-SelectedTask; if (-not $r) { return }
    $files = Get-ExistingFiles $r
    if (-not $files.Count) { [System.Windows.Forms.MessageBox]::Show("No non-Microsoft files to scan for this task (they are missing, or they are Windows' own programs).", 'Nothing to scan', 'OK', 'Information') | Out-Null; return }
    if (-not (Get-Command Start-MpScan -ErrorAction SilentlyContinue)) {
        [System.Windows.Forms.MessageBox]::Show("Microsoft Defender is not available here (another antivirus may be in charge). Scan these files with your antivirus:`n`n$($files -join "`n")", 'Defender not available', 'OK', 'Information') | Out-Null; return
    }
    $form.Cursor = 'WaitCursor'
    $out = @()
    foreach ($f in $files) {
        $status.Text = "Microsoft Defender is scanning $f ..."; [System.Windows.Forms.Application]::DoEvents()
        try { Start-MpScan -ScanType CustomScan -ScanPath $f -ErrorAction Stop } catch { $out += "$f`n   Scan failed: $($_.Exception.Message)"; continue }
        $hits = @(Get-MpThreatDetection -ErrorAction SilentlyContinue | Where-Object { ($_.Resources -join ';').ToLower().Contains($f.ToLower()) })
        if ($hits.Count) {
            $names = @(); foreach ($h in $hits) { $t = Get-MpThreat -ThreatID $h.ThreatID -ErrorAction SilentlyContinue; if ($t) { $names += $t.ThreatName } else { $names += "threat ID $($h.ThreatID)" } }
            $out += "$f`n   MALWARE FOUND: $(($names | Select-Object -Unique) -join ', ')$(if (-not (Test-Path -LiteralPath $f)) { '  (Defender already removed the file)' })"
        } else {
            $out += "$f`n   Clean - Defender found nothing."
        }
    }
    $form.Cursor = 'Default'
    $status.Text = 'Defender scan finished.'
    [System.Windows.Forms.MessageBox]::Show(($out -join "`n`n") + "`n`nIf malware was found, also delete the task so it cannot bring it back.", 'Microsoft Defender result', 'OK', 'Information') | Out-Null
}
$btnTaskDefender.Add_Click($onTaskDefender)

$onTaskVT = {
    $r = Get-SelectedTask; if (-not $r) { return }
    $f = @(Get-ExistingFiles $r) | Select-Object -First 1
    if (-not $f) { [System.Windows.Forms.MessageBox]::Show("No non-Microsoft file to look up for this task.", 'Nothing to look up', 'OK', 'Information') | Out-Null; return }
    try { $h = (Get-FileHash -LiteralPath $f -Algorithm SHA256 -ErrorAction Stop).Hash } catch { return }
    if ([System.Windows.Forms.MessageBox]::Show("Open VirusTotal for:`n$f`n`nOnly the file's fingerprint (SHA256) is sent, not the file itself. 'Not found' there just means nobody has uploaded this file yet.", 'VirusTotal', 'OKCancel', 'Information') -eq 'OK') {
        Start-Process "https://www.virustotal.com/gui/file/$h"
    }
}
$btnTaskVT.Add_Click($onTaskVT)

$btnTaskOffline.Add_Click({
    if (-not (Get-Command Start-MpWDOScan -ErrorAction SilentlyContinue)) { [System.Windows.Forms.MessageBox]::Show('Microsoft Defender Offline is not available on this PC.', 'Not available', 'OK', 'Information') | Out-Null; return }
    $a = [System.Windows.Forms.MessageBox]::Show("Microsoft Defender Offline scan RESTARTS THE PC right away and scans for about 15 minutes before Windows starts. It can remove malware that hides or protects itself.`n`nSave your work and close other programs first.`n`nRestart and scan now?", 'Deep scan', 'YesNo', 'Warning')
    if ($a -eq 'Yes') { try { Start-MpWDOScan -ErrorAction Stop } catch { [System.Windows.Forms.MessageBox]::Show("Could not start it:`n$($_.Exception.Message)", 'Error', 'OK', 'Error') | Out-Null } }
})

$btnTaskRestore.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Pick a task backup to restore'; $dlg.Filter = 'Task backup (*.xml)|*.xml'
    if (Test-Path -LiteralPath $taskBackupDir) { $dlg.InitialDirectory = $taskBackupDir }
    if ($dlg.ShowDialog() -ne 'OK') { return }
    try {
        $text = Get-Content -LiteralPath $dlg.FileName -Raw -ErrorAction Stop
        $uri = [string]([xml]$text).Task.RegistrationInfo.URI
        if (-not $uri) { $uri = '\' + [System.IO.Path]::GetFileNameWithoutExtension($dlg.FileName) }
        $cut = $uri.LastIndexOf('\')
        $folder = $uri.Substring(0, $cut + 1); if (-not $folder) { $folder = '\' }
        $name = $uri.Substring($cut + 1)
        Register-ScheduledTask -Xml $text -TaskName $name -TaskPath $folder -ErrorAction Stop | Out-Null
        [System.Windows.Forms.MessageBox]::Show("Restored $folder$name.`n`nIf it was quarantined, its program file is still in quarantine.", 'Restored', 'OK', 'Information') | Out-Null
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not restore:`n$($_.Exception.Message)`n`nTasks that run as a specific user with a saved password must be re-created in Task Scheduler (Import Task...).", 'Error', 'OK', 'Error') | Out-Null
    }
})

$btnTaskBackups.Add_Click({ New-Item -ItemType Directory -Force -Path $ddHome | Out-Null; Start-Process explorer.exe "`"$ddHome`"" })
$btnTaskSched.Add_Click({ Start-Process taskschd.msc })

$tMenu = New-Object System.Windows.Forms.ContextMenuStrip
$tMenu.Items.Add('Disable / Enable').Add_Click($onTaskToggle)
$tMenu.Items.Add('Delete task').Add_Click({ Remove-SelectedTask $false })
$tMenu.Items.Add('Delete task + quarantine its files').Add_Click({ Remove-SelectedTask $true })
[void]$tMenu.Items.Add('-')
$tMenu.Items.Add('Open program folder').Add_Click($onTaskFolder)
$tMenu.Items.Add('Scan files with Defender').Add_Click($onTaskDefender)
$tMenu.Items.Add('Look up on VirusTotal').Add_Click($onTaskVT)
$tMenu.Items.Add('Copy details').Add_Click({ if ($txtTask.Text) { [System.Windows.Forms.Clipboard]::SetText($txtTask.Text) } })
$lvTasks.ContextMenuStrip = $tMenu

$tabs.Add_SelectedIndexChanged({ if ($tabs.SelectedTab -eq $tabTasks -and $script:taskResults -eq $null) { & $onTaskScan } })

# ---------- Start ----------
function Fill-Drives {
    $script:drives = @(Get-DriveList)
    $cmbDrive.Items.Clear()
    foreach ($d in $script:drives) { [void]$cmbDrive.Items.Add($d.Text) }
}
Fill-Drives
if ($cmbDrive.Items.Count -gt 0) { $cmbDrive.SelectedIndex = 0 }

$form.Controls.Add($tabs); $form.Controls.Add($top); $form.Controls.Add($status)
$tabs.BringToFront()
$form.Add_FormClosing({ if ($script:scanner) { $script:scanner.Cancel = $true } })
[void]$form.ShowDialog()
