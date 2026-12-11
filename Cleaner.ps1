# Windows PowerShell 5.1, x64
param([switch]$Elevated,[switch]$Resume)
$ErrorActionPreference='Stop'
function IsAdmin { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
if(-not (IsAdmin)){
    try { if($Elevated -or $Resume){throw '管理员权限不足'}; Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "'+$PSCommandPath+'" -Elevated') -Wait }catch{Write-Host $_ -ForegroundColor Red; $null=Read-Host '按回车退出'}
    exit
}
$vendor='(?i)\b(Siemens|SIMATIC|SINAMICS)\b'
$product='(?i)\b(TIA\s*Portal|STEP\s*7|WinCC|S7[- ]?PLCSIM|PLCSIM|Startdrive|TIA\s*Administrator|SIMATIC\s*NET|ProSave|Automation\s*License\s*Manager|TIA\s*Openness|TIA\s*Project\s*Server)\b'
$leafVendor='(?i)^(Siemens(?:\s+Automation)?|SIMATIC(?:\s+NET)?|SINAMICS|TIA\s*Portal(?:[ _-]*V?\d+(?:\.\d+)*)?|STEP\s*7(?:[ _-]*V?\d+(?:\.\d+)*)?|WinCC(?:\s+(?:Advanced|Professional|Unified|Runtime))*(?:[ _-]*V?\d+)?|S7[- ]?PLCSIM(?:\s+Advanced)?(?:[ _-]*V?\d+)?|Startdrive(?:\s+Advanced)?(?:[ _-]*V?\d+)?|Automation License Manager)$'
$taskName='XLiaovo-TIA-Cleanup-Resume'
$stateDir=Join-Path $env:ProgramFiles 'XLiaovo-TIA-Cleanup-Resume'
$script:roots=@(); $script:deferredPaths=@(); $script:scanErrors=@(); $script:offlineHiveWarnings=@(); $script:failures=@(); $script:reboot=$false; $script:resumeCount=0
function Info($s){Write-Host $s -ForegroundColor Cyan}
function Good($s){Write-Host "[DONE] $s" -ForegroundColor Green}
function Fail($s){$script:failures+= [string]$s;Write-Host "[FAIL] $s" -ForegroundColor Red}
function ScanError($s){$script:scanErrors+= [string]$s;Write-Host "[WARN] $s" -ForegroundColor Yellow}
function OfflineHiveWarning($s){$script:offlineHiveWarnings+= [string]$s;Write-Host "[WARN] $s" -ForegroundColor Yellow}
function Run($title,[scriptblock]$body){try{$before=$script:deferredPaths.Count;& $body;if($script:deferredPaths.Count -gt $before){Write-Host "[待重启] $title" -ForegroundColor Yellow}else{Good $title}}catch{Fail "${title}: $($_.Exception.Message)"}}
function Norm($s){if(-not $s){return ''};[Environment]::ExpandEnvironmentVariables(([string]$s).Trim().Trim('"'))}
function Exe($s){$s=[Environment]::ExpandEnvironmentVariables([string]$s).Trim();if($s -match '^"([^"\r\n]+)"\s*(.*)$'){return @($Matches[1],$Matches[2])};if($s -match '^(.+?\.(?:exe|dll|sys|ocx|com|bat|cmd))(?:\s+(.*))?$'){return @($Matches[1],$Matches[2])};return @('','')}
function Under($p,$r){$p -and $r -and ($p.Equals($r,[StringComparison]::OrdinalIgnoreCase) -or $p.StartsWith($r.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase))}
function Owned($p){$p=Norm $p;if($p -notmatch '^[A-Za-z]:\\'){return $false};try{$p=[IO.Path]::GetFullPath($p)}catch{return $false};foreach($r in $script:roots){if(Under $p $r){return $true}};return $false}
function OwnedCommand($s){$parts=Exe $s; if(Owned $parts[0]){return $true}; return (Owned (Norm $s))}
function SignedBy($p,$rx){try{$s=Get-AuthenticodeSignature -LiteralPath $p;return ($s.Status -eq 'Valid' -and $s.SignerCertificate.Subject -match $rx)}catch{return $false}}
function IsTarget($a){$a.DisplayName -and (($a.Publisher -match $vendor) -or ($a.DisplayName -match $vendor) -or (($a.DisplayName -match $product) -and (Owned $a.InstallLocation)) -or ($a.DisplayName -match '^(TIA Portal|S7[- ]?PLCSIM|Automation License Manager|SINAMICS Startdrive)\b'))}
function Plain($p){$cur=[IO.Path]::GetFullPath($p);while($cur){if(Test-Path -LiteralPath $cur){$i=Get-Item -LiteralPath $cur -Force;if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){return $false}};$parent=[IO.Directory]::GetParent($cur);if(-not $parent){break};$cur=$parent.FullName};return $true}
function SafeRoot($p,[switch]$Explicit,[switch]$Recorded){try{$p=Norm $p;if($p -notmatch '^[A-Za-z]:\\'){return $false};$p=[IO.Path]::GetFullPath($p).TrimEnd('\');if($p -notmatch '^[A-Za-z]:\\.+'){return $false};if(-not (Plain $p)){return $false};if(Under $PSCommandPath $p){return $false};foreach($sys in @($env:SystemRoot,$env:ProgramFiles,${env:ProgramFiles(x86)},$env:CommonProgramFiles,${env:CommonProgramFiles(x86)},$env:ProgramData,(Join-Path $env:SystemDrive 'Users'),$env:USERPROFILE,$stateDir)){if($sys -and ((Under $sys $p) -or ((Under $p $env:SystemRoot)))){return $false}};foreach($profile in $script:profiles){if(Under $profile.LocalPath $p){return $false}};if((Split-Path $p -Leaf) -match $leafVendor -or $Recorded){return $true};if($Explicit -and (Test-Path -LiteralPath $p -PathType Container)){foreach($profile in $script:profiles){if(Under $profile.LocalPath $p){return $false}};$exes=@(Get-ChildItem -LiteralPath $p -File -Filter '*.exe' -ErrorAction Stop);if($exes.Count -and -not @($exes | Where-Object {-not(SignedBy $_.FullName $vendor)}).Count){return $true}};return $false}catch{return $false}}
function AddRoot($p,[switch]$Explicit,[switch]$Recorded){if($p -and (SafeRoot $p -Explicit:$Explicit -Recorded:$Recorded)){$p=[IO.Path]::GetFullPath((Norm $p)).TrimEnd('\');if($p -notin $script:roots){$script:roots+= $p}}}
function ExpandGuid([string]$s){if($s -notmatch '^[a-fA-F0-9]{32}$'){return ''};function Rev($v){$c=$v.ToCharArray();[array]::Reverse($c);-join $c};$t='';for($i=16;$i -lt 32;$i+=2){$t+=$s.Substring($i+1,1)+$s.Substring($i,1)};'{'+(Rev $s.Substring(0,8))+'-'+(Rev $s.Substring(8,4))+'-'+(Rev $s.Substring(12,4))+'-'+$t.Substring(0,4)+'-'+$t.Substring(4)+'}'}
function ProductCode($a){if($a.WindowsInstaller -eq 1 -and $a.PSChildName -match '^\{[a-fA-F0-9-]{36}\}$'){return $a.PSChildName};if($a.UninstallString -match '(?i)msiexec(?:\.exe)?\s+[/\-][ix]\s*(\{[0-9a-f-]{36}\})'){return $Matches[1]};return ''}
function Inventory {
    $keys=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
    foreach($u in Get-ChildItem Registry::HKEY_USERS){if($u.PSChildName -match '^S-1-5-21-[\d-]+$'){$keys+= @($u.PSPath+'\Software\Microsoft\Windows\CurrentVersion\Uninstall',$u.PSPath+'\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')}}
    foreach($k in $keys){if(Test-Path -LiteralPath $k){foreach($sub in Get-ChildItem -LiteralPath $k){$a=Get-ItemProperty -LiteralPath $sub.PSPath;if(IsTarget $a){$a}}}}
}
function MsiInventory {
    $ud='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData';if(-not(Test-Path $ud)){return}
    foreach($u in Get-ChildItem $ud){$p=Join-Path $u.PSPath 'Products';if(-not(Test-Path -LiteralPath $p)){continue};foreach($k in Get-ChildItem -LiteralPath $p){$ip=Join-Path $k.PSPath 'InstallProperties';if(Test-Path -LiteralPath $ip){$a=Get-ItemProperty -LiteralPath $ip;if(IsTarget $a){[pscustomobject]@{Name=$a.DisplayName;Code=(ExpandGuid $k.PSChildName);Sid=$u.PSChildName;Data=$a;Packed=$k.PSChildName}}}}}
}
function DiscoverRoots {
    $profiles=@(Get-CimInstance Win32_UserProfile | Where-Object {-not $_.Special -and $_.LocalPath});$script:profiles=$profiles
    $bases=@($env:ProgramFiles,${env:ProgramFiles(x86)},$env:CommonProgramFiles,${env:CommonProgramFiles(x86)},$env:ProgramData,$env:LOCALAPPDATA,$env:APPDATA,$env:TEMP,(Join-Path $env:SystemRoot 'Temp'))
    foreach($p in $profiles){foreach($s in 'AppData\Local','AppData\Roaming','AppData\LocalLow','AppData\Local\Temp'){$bases+= Join-Path $p.LocalPath $s}}
    foreach($d in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3'){foreach($s in '\','\Program Files','\Program Files (x86)','\ProgramData','\Program Files\Common Files','\Program Files (x86)\Common Files'){$bases+= $d.DeviceID+$s}}
    foreach($b in $bases | Where-Object {$_} | Sort-Object -Unique){AddRoot (Join-Path $b 'Siemens');if((Test-Path -LiteralPath $b -PathType Container) -and (Plain $b)){foreach($d in Get-ChildItem -LiteralPath $b -Directory -Force -ErrorAction Stop){if($d.Name -match $leafVendor){AddRoot $d.FullName}}}}
    foreach($a in @(Inventory)){AddRoot $a.InstallLocation -Explicit}
    foreach($m in @(MsiInventory)){AddRoot $m.Data.InstallLocation -Explicit}
    # Registry installation paths and service executable directories: only exact vendor folder names.
    foreach($s in Get-CimInstance Win32_Service){if(($s.DisplayName+' '+$s.Name+' '+$s.PathName) -match $vendor){$x=(Exe $s.PathName)[0];if($x -match '^[A-Za-z]:\\'){for($p=Split-Path $x -Parent;$p -and $p -match '^[A-Za-z]:\\.+'){$n=Split-Path $p -Leaf;if($n -match $leafVendor){AddRoot $p;break};$p=Split-Path $p -Parent}}}}
    $script:profiles=$profiles
}
# Native read-only private user hive access; no globally mounted HKU keys.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using Microsoft.Win32;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ComponentModel;
public static class TiaNative {
 [DllImport("advapi32.dll", CharSet=CharSet.Unicode)] public static extern int RegLoadAppKey(string file, out SafeRegistryHandle handle, int access, int options, int reserved);
 [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool MoveFileEx(string oldName, string newName, int flags);
 [StructLayout(LayoutKind.Sequential)] private struct Luid { public uint Low; public int High; }
 [StructLayout(LayoutKind.Sequential)] private struct TokenPrivileges { public uint Count; public Luid Id; public uint Attributes; }
 [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentProcess();
 [DllImport("kernel32.dll", SetLastError=true)] private static extern bool CloseHandle(IntPtr h);
 [DllImport("advapi32.dll", SetLastError=true)] private static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr token);
 [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)] private static extern bool LookupPrivilegeValue(string system, string name, out Luid id);
 [DllImport("advapi32.dll", SetLastError=true)] private static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokenPrivileges state, int size, out TokenPrivileges previous, out int returned);
 private static SecurityIdentifier CurrentSid() { using (WindowsIdentity id=WindowsIdentity.GetCurrent()) { return id.User; } }
 // Open the key itself, not the destination of a REG_LINK symbolic link.
 [DllImport("advapi32.dll", CharSet=CharSet.Unicode, EntryPoint="RegOpenKeyExW", ExactSpelling=true)] private static extern int RegOpenKeyEx(SafeRegistryHandle parent, string path, int options, int access, out SafeRegistryHandle key);
 [DllImport("advapi32.dll", CharSet=CharSet.Unicode, EntryPoint="RegQueryValueExW", ExactSpelling=true)] private static extern int RegQueryValueEx(SafeRegistryHandle key, string name, IntPtr reserved, out uint type, IntPtr data, ref uint size);
 [DllImport("advapi32.dll", CharSet=CharSet.Unicode, EntryPoint="RegEnumKeyExW", ExactSpelling=true)] private static extern int RegEnumKeyEx(SafeRegistryHandle key, uint index, System.Text.StringBuilder name, ref uint length, IntPtr reserved, IntPtr keyClass, IntPtr classLength, IntPtr lastWriteTime);
 [DllImport("advapi32.dll", ExactSpelling=true)] private static extern int RegSetKeySecurity(SafeRegistryHandle key, uint information, byte[] descriptor);
 [DllImport("ntdll.dll", ExactSpelling=true)] private static extern int NtDeleteKey(SafeRegistryHandle key);
 [DllImport("ntdll.dll", ExactSpelling=true)] private static extern uint RtlNtStatusToDosError(int status);
 private const int OPEN_LINK=8, QUERY_VALUE=1, ENUM_SUBKEYS=8, DELETE=0x10000, WRITE_DAC=0x40000, WRITE_OWNER=0x80000;
 private static int ViewMask(RegistryKey root) {
   return root.View==RegistryView.Registry32 ? 0x200 : (root.View==RegistryView.Registry64 ? 0x100 : 0);
 }
 private static void CheckRegistryResult(int error, string operation, string path) {
   if(error==0) return;
   string message=operation+" : "+path+" (Win32 "+error+"): "+new Win32Exception(error).Message;
   if(error==5) throw new UnauthorizedAccessException(message);
   throw new Win32Exception(error,message);
 }
 private static SafeRegistryHandle OpenRegistryNode(SafeRegistryHandle parent, string name, int view, int access, bool allowMissing, string displayPath) {
   SafeRegistryHandle key;
   int result=RegOpenKeyEx(parent,name,OPEN_LINK,access|view,out key);
   if(result==0) return key;
   if(key!=null) key.Dispose();
   if(allowMissing && (result==2 || result==3)) return null;
   CheckRegistryResult(result,"RegOpenKeyEx",displayPath);
   return null;
 }
 private static bool IsRegistryLink(SafeRegistryHandle key, string path) {
   uint type=0, size=0;
   int result=RegQueryValueEx(key,"SymbolicLinkValue",IntPtr.Zero,out type,IntPtr.Zero,ref size);
   if(result==2) return false;
   CheckRegistryResult(result,"RegQueryValueEx",path);
   return type==6;
 }
 public static bool RegistryTreeExists(RegistryKey root, string path) {
   using(SafeRegistryHandle key=OpenRegistryNode(root.Handle,path,ViewMask(root),QUERY_VALUE,true,path)) { return key!=null; }
 }
 private static void GrantRegistryNode(SafeRegistryHandle parent, string name, int view, string path, SecurityIdentifier sid) {
   // Change permissions on this exact handle, including when it is a symbolic link.
   using(SafeRegistryHandle key=OpenRegistryNode(parent,name,view,WRITE_OWNER,true,path)) {
     if(key==null) return;
     RegistrySecurity owner=new RegistrySecurity(); owner.SetOwner(sid);
     CheckRegistryResult(RegSetKeySecurity(key,1u,owner.GetSecurityDescriptorBinaryForm()),"RegSetKeySecurity(owner)",path);
   }
   using(SafeRegistryHandle key=OpenRegistryNode(parent,name,view,WRITE_DAC,true,path)) {
     if(key==null) return;
     RegistrySecurity acl=new RegistrySecurity(); acl.SetAccessRuleProtection(true,false);
     foreach(SecurityIdentifier who in new SecurityIdentifier[] {sid,new SecurityIdentifier("S-1-5-32-544"),new SecurityIdentifier("S-1-5-18")})
       acl.AddAccessRule(new RegistryAccessRule(who,RegistryRights.FullControl,InheritanceFlags.None,PropagationFlags.None,AccessControlType.Allow));
     CheckRegistryResult(RegSetKeySecurity(key,0x80000004u,acl.GetSecurityDescriptorBinaryForm()),"RegSetKeySecurity(DACL)",path);
   }
 }
 private static SafeRegistryHandle OpenRegistryForDelete(SafeRegistryHandle parent, string name, int view, string path, SecurityIdentifier repairSid) {
   try { return OpenRegistryNode(parent,name,view,DELETE|QUERY_VALUE|ENUM_SUBKEYS,true,path); }
   catch(UnauthorizedAccessException) {
     if(repairSid==null) throw;
     GrantRegistryNode(parent,name,view,path,repairSid);
     return OpenRegistryNode(parent,name,view,DELETE|QUERY_VALUE|ENUM_SUBKEYS,true,path);
   }
 }
 private static void DeleteRegistryTreeCore(SafeRegistryHandle parent, string name, int view, string path, SecurityIdentifier repairSid) {
   using(SafeRegistryHandle key=OpenRegistryForDelete(parent,name,view,path,repairSid)) {
     if(key==null) return;
     bool link=IsRegistryLink(key,path);
     if(!link) {
       // Snapshot names before deleting them; never traverse the destination of a link.
       System.Collections.Generic.List<string> children=new System.Collections.Generic.List<string>();
       for(uint i=0;;i++) {
         System.Text.StringBuilder child=new System.Text.StringBuilder(256); uint length=(uint)child.Capacity;
         int result=RegEnumKeyEx(key,i,child,ref length,IntPtr.Zero,IntPtr.Zero,IntPtr.Zero,IntPtr.Zero);
         if(result==259) break;
         CheckRegistryResult(result,"RegEnumKeyEx",path);
         children.Add(child.ToString());
       }
       foreach(string child in children) DeleteRegistryTreeCore(key,child,view,path+"\\"+child,repairSid);
     }
     // Delete by the OPEN_LINK handle. This works for orphan links as well as normal leaf keys.
     int status=NtDeleteKey(key);
     if(status!=0) CheckRegistryResult((int)RtlNtStatusToDosError(status),"NtDeleteKey",path);
   }
 }
 public static void DeleteRegistryTree(RegistryKey root, string path, bool repairPermissions) {
   if(String.IsNullOrEmpty(path)) throw new ArgumentException("Empty registry path");
   if(!repairPermissions) { DeleteRegistryTreeCore(root.Handle,path,ViewMask(root),path,null); return; }
   IntPtr token; if(!OpenProcessToken(GetCurrentProcess(),0x28,out token)) throw new Win32Exception(Marshal.GetLastWin32Error());
   try {
     Luid id; if(!LookupPrivilegeValue(null,"SeTakeOwnershipPrivilege",out id)) throw new Win32Exception(Marshal.GetLastWin32Error());
     TokenPrivileges state=new TokenPrivileges { Count=1, Id=id, Attributes=2 }, old; int length;
     if(!AdjustTokenPrivileges(token,false,ref state,Marshal.SizeOf(typeof(TokenPrivileges)),out old,out length)) throw new Win32Exception(Marshal.GetLastWin32Error());
     int err=Marshal.GetLastWin32Error(); if(err!=0) throw new Win32Exception(err);
     try { DeleteRegistryTreeCore(root.Handle,path,ViewMask(root),path,CurrentSid()); }
     finally { TokenPrivileges ignored; int unused; if(old.Count!=0) AdjustTokenPrivileges(token,false,ref old,Marshal.SizeOf(typeof(TokenPrivileges)),out ignored,out unused); }
   } finally { CloseHandle(token); }
 }

}
'@
function OpenHive($d,[bool]$write){
    if($d.File){$h=$null;$access=0x20019;if($write){$access=0xF003F};$ret=[TiaNative]::RegLoadAppKey($d.File,[ref]$h,$access,1,0);if($ret -ne 0){throw "RegLoadAppKey $ret : $($d.File)"};return [Microsoft.Win32.RegistryKey]::FromHandle($h,[Microsoft.Win32.RegistryView]::Default)}
    return [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$d.Hive,[Microsoft.Win32.RegistryView]$d.View)
}
function Descriptors {
    foreach($v in 'Registry64','Registry32'){[pscustomobject]@{Hive='LocalMachine';View=$v;File='';Prefix='SOFTWARE\';Label="HKLM/$v";ClassesOnly=$false}}
    foreach($u in Get-ChildItem Registry::HKEY_USERS){if($u.PSChildName -match '^S-1-5-21-[\d-]+$') {foreach($v in 'Registry64','Registry32'){[pscustomobject]@{Hive='Users';View=$v;File='';Prefix=$u.PSChildName+'\Software\';Label="HKU/$($u.PSChildName)/$v";ClassesOnly=$false}}}}
    foreach($p in $script:profiles){if(-not $p.Loaded -and (Split-Path $p.LocalPath -Leaf) -ine 'CodexSandboxOffline'){$f=Join-Path $p.LocalPath 'NTUSER.DAT';if(Test-Path -LiteralPath $f){[pscustomobject]@{Hive='';View='Default';File=$f;Prefix='Software\';Label=$p.LocalPath;ClassesOnly=$false}};$f=Join-Path $p.LocalPath 'AppData\Local\Microsoft\Windows\UsrClass.dat';if(Test-Path -LiteralPath $f){[pscustomobject]@{Hive='';View='Default';File=$f;Prefix='';Label=$f;ClassesOnly=$true}}}}
}
function Item($kind,$group,$name,$data){[pscustomobject]@{Kind=$kind;Group=$group;Name=[string]$name;Data=$data}}
function RegItem($d,$p,$value=$null){Item 'Reg' '注册表' ($d.Label+'\'+$p+$(if($null -ne $value){' : '+$value})) @{D=$d;Path=$p;Value=$value}}
function RegistryPlan {
    foreach($d in Descriptors){$base=$null;try{$base=OpenHive $d $false;$prefix=$d.Prefix
        if(-not $d.ClassesOnly){foreach($name in 'Siemens','SIMATIC','SINAMICS'){foreach($sub in $(if($d.File){@($name,('WOW6432Node\'+$name))}else{@($name)})){$path=$prefix+$sub;if([TiaNative]::RegistryTreeExists($base,$path)){RegItem $d $path}}}
            if($d.File -and -not $d.ClassesOnly){$up=$prefix+'Microsoft\Windows\CurrentVersion\Uninstall';$uk=$base.OpenSubKey($up);if($uk){try{foreach($un in $uk.GetSubKeyNames()){$us=$uk.OpenSubKey($un);if($us){try{$dn=[string]$us.GetValue('DisplayName');$pub=[string]$us.GetValue('Publisher');if($dn -and ($dn -match $vendor -or $pub -match $vendor)){Item 'OfflineProduct' '安装记录' ($d.Label+' : '+$dn) @{D=$d;Path=$up+'\'+$un;Name=$dn;Code=$un;Command=[string]$us.GetValue('UninstallString')}}}finally{$us.Dispose()}}}}finally{$uk.Dispose()}}}
            foreach($leaf in 'Run','RunOnce','RunServices','RunServicesOnce'){$path=$prefix+'Microsoft\Windows\CurrentVersion\'+$leaf;$k=$base.OpenSubKey($path);if($k){try{foreach($n in $k.GetValueNames()){if(OwnedCommand ($k.GetValue($n))){Item 'Reg' '启动及任务' ($d.Label+'\'+$path+' : '+$n) @{D=$d;Path=$path;Value=$n}}}}finally{$k.Dispose()}}}
            $path=$prefix+'Microsoft\Windows\CurrentVersion\App Paths';$k=$base.OpenSubKey($path);if($k){try{foreach($n in $k.GetSubKeyNames()){$s=$k.OpenSubKey($n);if($s){try{if(OwnedCommand ($s.GetValue(''))){RegItem $d ($path+'\'+$n)}}finally{$s.Dispose()}}}}finally{$k.Dispose()}}
        }
        $classes=$prefix+'Classes\';if($d.ClassesOnly){$classes=''}
        if($d.ClassesOnly){$c=$base}else{$c=$base.OpenSubKey($classes.TrimEnd('\'))};if(-not $c){continue}
        try{
            $cls=$c.OpenSubKey('CLSID');$ownedIds=@();$appIds=@();$typeIds=@();$progIds=@();$externalApp=@();$externalType=@();$externalProg=@()
            if($cls){try{$names=$cls.GetSubKeyNames();$i=0;foreach($n in $names){$i++;if($i%1000 -eq 0){Write-Progress -Activity 'COM 注册表扫描' -Status "$($d.Label) $i/$($names.Count)" -PercentComplete (100*$i/[Math]::Max(1,$names.Count))};$s=$cls.OpenSubKey($n);if(-not $s){continue};try{$yes=$false;$no=$false;foreach($leaf in 'InprocServer32','LocalServer32','InprocHandler32','InprocServer','LocalServer'){$v=$s.OpenSubKey($leaf);if($v){try{$raw=$v.GetValue('');if($raw){if(OwnedCommand $raw){$yes=$true}elseif($raw -notmatch '(?i)(^|\\)mscoree\.dll$'){$no=$true}};$cb=$v.GetValue('CodeBase');if($cb){try{$uri=[uri]$cb;if($uri.IsFile -and (Owned $uri.LocalPath)){$yes=$true}else{$no=$true}}catch{$no=$true}}}finally{$v.Dispose()}}};$app=[string]$s.GetValue('AppID');$type='';$prog=@();foreach($leaf in 'TypeLib','ProgID','VersionIndependentProgID'){$v=$s.OpenSubKey($leaf);if($v){try{$val=[string]$v.GetValue('');if($val){if($leaf -eq 'TypeLib'){$type=$val}else{$prog+=$val}}}finally{$v.Dispose()}}};if($yes -and -not $no){$ownedIds+=$n;if($app){$appIds+=$app};if($type){$typeIds+=$type};$progIds+=$prog;RegItem $d ($classes+'CLSID\'+$n)}else{if($app){$externalApp+=$app};if($type){$externalType+=$type};$externalProg+=$prog}}finally{$s.Dispose()}}}finally{$cls.Dispose();Write-Progress -Activity 'COM 注册表扫描' -Completed}}
            foreach($n in $appIds | Sort-Object -Unique){if($n -notin $externalApp){$k=$c.OpenSubKey('AppID\'+$n);if($k){$k.Dispose();RegItem $d ($classes+'AppID\'+$n)}}}
            foreach($n in $typeIds | Sort-Object -Unique){if($n -notin $externalType){$k=$c.OpenSubKey('TypeLib\'+$n);if($k){$k.Dispose();RegItem $d ($classes+'TypeLib\'+$n)}}}
            foreach($n in $progIds | Sort-Object -Unique){if($n -notin $externalProg -and $n -notmatch '\\'){$k=$c.OpenSubKey($n);if($k){$k.Dispose();RegItem $d ($classes+$n)}}}
            # File associations and vendor-named ProgIDs: require command or CLSID ownership.
            foreach($n in $c.GetSubKeyNames()){if($n -notmatch '^\.' -and $n -notmatch $vendor -and $n -notmatch $product){continue};$k=$c.OpenSubKey($n);if(-not $k){continue};try{$val=[string]$k.GetValue('');$cmd=$k.OpenSubKey('shell\open\command');$cl=$k.OpenSubKey('CLSID');$yes=($n -match '^\.' -and $val -in $progIds -and $val -notin $externalProg);if($cmd){try{if(OwnedCommand ($cmd.GetValue(''))){$yes=$true}}finally{$cmd.Dispose()}};if($cl){try{if([string]$cl.GetValue('') -in $ownedIds){$yes=$true}}finally{$cl.Dispose()}};if($yes){RegItem $d ($classes+$n)}}finally{$k.Dispose()}}
        }finally{if($c -ne $base){$c.Dispose()}}
    }catch{if($d.File -and -not $base -and $_.Exception.Message -match '^RegLoadAppKey \d+ : '){OfflineHiveWarning "离线用户注册表无法读取，暂不处理：$($d.File) ($($_.Exception.Message))"}else{ScanError "注册表 $($d.Label): $_"}}finally{if($base){$base.Dispose()}}}
}
function ScanGroup($name,[scriptblock]$body){$before=$script:scanErrors.Count+$script:offlineHiveWarnings.Count;try{$result=@(& $body);$tag='DONE';$color='Green';if(($script:scanErrors.Count+$script:offlineHiveWarnings.Count) -gt $before){$tag='WARN';$color='Yellow'};Write-Host "[$tag] $name : $($result.Count) 项" -ForegroundColor $color;$result}catch{ScanError "${name}: $($_.Exception.Message)"}}
function SqlPlan {
    foreach($view in 'Registry64','Registry32'){$b=[Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$view);try{$k=$b.OpenSubKey('SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL');if(-not $k){continue};try{foreach($n in $k.GetValueNames()){if($n -notmatch '^(WINCC(?:[_\d]*)?|SIMATIC(?:[_\d]*)?)$'){continue};$id=[string]$k.GetValue($n);$s=$b.OpenSubKey('SOFTWARE\Microsoft\Microsoft SQL Server\'+$id+'\Setup');$setup='';if($s){try{$setup=[string]$s.GetValue('SQLPath')}finally{$s.Dispose()}};Item 'Sql' '其他残留' "SQL Server 实例 $n" @{Name=$n;Id=$id;Path=$setup}}}finally{$k.Dispose()}}finally{$b.Dispose()}}
}
function IisPlan {
    $appcmd=Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe';if(-not(Test-Path $appcmd)){return}
    $raw=& $appcmd list vdir /xml;if($LASTEXITCODE -ne 0){throw 'IIS 虚拟目录枚举失败'};[xml]$xml=($raw -join "`n")
    foreach($v in $xml.appcmd.VDIR){if(Owned (Norm $v.physicalPath)){Item 'IisVdir' '其他残留' ('IIS '+$v.'VDIR.NAME') @{Name=[string]$v.'VDIR.NAME';Path=[string]$v.physicalPath}}}
    # Delete only sites whose every virtual directory points inside target roots.
    $raw=& $appcmd list site /xml;if($LASTEXITCODE -ne 0){throw 'IIS 站点枚举失败'};[xml]$sites=($raw -join "`n")
    foreach($s in $sites.appcmd.SITE){$name=[string]$s.'SITE.NAME';$dirs=@($xml.appcmd.VDIR | Where-Object {([string]$_.'VDIR.NAME').StartsWith($name+'/',[StringComparison]::OrdinalIgnoreCase)});if($dirs.Count -and @($dirs | Where-Object {-not(Owned (Norm $_.physicalPath))}).Count -eq 0){Item 'IisSite' '其他残留' ('IIS 站点 '+$name) $name}}
    $raw=& $appcmd list app /xml;if($LASTEXITCODE -ne 0){throw 'IIS 应用枚举失败'};[xml]$apps=($raw -join "`n")
    $raw=& $appcmd list apppool /xml;if($LASTEXITCODE -ne 0){throw 'IIS 应用池枚举失败'};[xml]$pools=($raw -join "`n")
    foreach($p in $pools.appcmd.APPPOOL){$n=[string]$p.'APPPOOL.NAME';if($n -match $vendor -or $n -match $product){$used=@($apps.appcmd.APP | Where-Object {$_.'APPPOOL.NAME' -eq $n});if(-not $used.Count){Item 'IisPool' '其他残留' ('IIS 应用池 '+$n) $n}}}
}
function Scan {
    $script:scanErrors=@();$script:offlineHiveWarnings=@();$plan=@()
    $plan+= @(ScanGroup '软件组件' {foreach($a in @(Inventory)){Item 'Product' '软件组件' $a.DisplayName $a}})
    $plan+= @(ScanGroup '安装记录' {foreach($m in @(MsiInventory)){Item 'Msi' '安装记录' ($m.Name+' '+$m.Code+' '+$m.Sid) $m}})
    $plan+= @(ScanGroup '注册表' {RegistryPlan})
    $plan+= @(ScanGroup '文件残留' {foreach($r in $script:roots){if(Test-Path -LiteralPath $r){Item 'Directory' '文件残留' $r $r}}})
    $plan+= @(ScanGroup '进程及服务' {
        foreach($p in Get-CimInstance Win32_Process){if((Owned $p.ExecutablePath) -or ($p.Name -match '^(Siemens\.Automation\.|S7[-_.]?PLCSIM|HmiRTm|Startdrive)' -and $p.ExecutablePath -and (SignedBy $p.ExecutablePath $vendor))){Item 'Process' '进程及服务' ($p.Name+' PID '+$p.ProcessId) $p}}
        foreach($s in Get-CimInstance Win32_Service){if((OwnedCommand $s.PathName) -or (($s.DisplayName+' '+$s.Name) -match $vendor)){Item 'Service' '进程及服务' ($s.Name+' '+$s.DisplayName) $s}}
    })
    $plan+= @(ScanGroup '驱动及网络' {
        foreach($d in Get-WindowsDriver -Online | Where-Object {$_.ProviderName -match $vendor -and $_.Driver -match '^oem\d+\.inf$'}){Item 'Driver' '驱动及网络' ($d.Driver+' '+$d.ProviderName) $d}
        foreach($d in Get-CimInstance Win32_PnPSignedDriver | Where-Object {$_.DriverProviderName -match $vendor -and $_.DeviceID}){Item 'Device' '驱动及网络' ($d.DeviceName+' '+$d.DeviceID) $d}
        foreach($n in Get-NetAdapter -IncludeHidden | Where-Object {$_.InterfaceDescription -match $vendor}){Item 'Adapter' '驱动及网络' ($n.Name+' '+$n.InterfaceDescription) $n}
        foreach($b in Get-NetAdapterBinding -Name '*' -IncludeHidden -AllBindings | Where-Object {($_.DisplayName+' '+$_.ComponentID) -match $vendor} | Sort-Object ComponentID -Unique){Item 'Binding' '驱动及网络' ($b.DisplayName+' '+$b.ComponentID) $b}
        foreach($d in Get-CimInstance Win32_SystemDriver){if((OwnedCommand $d.PathName) -or (($d.Name+' '+$d.DisplayName) -match $vendor)){Item 'KernelService' '驱动及网络' ($d.Name+' '+$d.DisplayName) $d}}
    })
    $plan+= @(ScanGroup '启动及任务' {foreach($t in Get-ScheduledTask){if(($t.TaskName+' '+$t.TaskPath) -match $vendor -or @($t.Actions | Where-Object {Owned (Norm $_.Execute)}).Count){Item 'Task' '启动及任务' ($t.TaskPath+$t.TaskName) $t}}})
    $plan+= @(ScanGroup '其他残留' {
        $fw=@(Get-NetFirewallRule -PolicyStore PersistentStore);$fwOwned=@{};foreach($filter in Get-NetFirewallApplicationFilter -PolicyStore PersistentStore){if(Owned (Norm $filter.Program)){foreach($r in Get-NetFirewallRule -AssociatedNetFirewallApplicationFilter $filter){$fwOwned[$r.Name]=$true}}};foreach($f in $fw){if(($f.DisplayName+' '+$f.Group) -match $vendor -or $fwOwned.ContainsKey($f.Name)){Item 'Firewall' '其他残留' $f.DisplayName $f.Name}}
        foreach($scope in 'Machine','User'){$envs=[Environment]::GetEnvironmentVariables($scope);foreach($key in $envs.Keys){$v=[string]$envs[$key];if($key -eq 'Path'){foreach($p in $v.Split(';')){if(Owned (Norm $p)){Item 'Path' '其他残留' "$scope PATH $p" @{Scope=$scope;Value=$p}}}}elseif($key -match '^(SIEMENS|SIMATIC|SINAMICS|TIA_PORTAL)[_A-Z0-9]*$' -or (Owned (Norm $v))){Item 'Env' '其他残留' "$scope $key" @{Scope=$scope;Key=$key}}}}
        $shell=New-Object -ComObject WScript.Shell;try{$folders=@([Environment]::GetFolderPath('CommonDesktopDirectory'),[Environment]::GetFolderPath('CommonPrograms'),[Environment]::GetFolderPath('DesktopDirectory'),[Environment]::GetFolderPath('Programs'));foreach($p in $script:profiles){$folders+= @( (Join-Path $p.LocalPath 'Desktop'),(Join-Path $p.LocalPath 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs'))};foreach($f in $folders | Where-Object {$_} | Sort-Object -Unique){if((Test-Path -LiteralPath $f) -and (Plain $f)){foreach($l in Get-ChildItem -LiteralPath $f -Filter '*.lnk' -File -Recurse -Force){if(-not(Plain $l.FullName)){continue};$s=$shell.CreateShortcut($l.FullName);try{if(Owned (Norm $s.TargetPath)){Item 'Link' '其他残留' $l.FullName $l.FullName}}finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($s)}}}}}finally{[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)}
        foreach($g in Get-LocalGroup){if($g.Name -match '^(Siemens|SIMATIC|SINAMICS|WinCC)([ _-].*)?$'){Item 'Group' '其他残留' ('本地组 '+$g.Name) $g.Name}}
        SqlPlan;IisPlan
    })
    # Same item objects drive the preview, mutation and post-scan. Dedupe by kind and name.
    @($plan | Sort-Object Kind,Name -Unique)
}
function Native($exe,[string[]]$argv,[int[]]$ok=@(0)){
    & $exe @argv | Out-Host;$code=$LASTEXITCODE;if($code -notin $ok){throw "$exe 退出码 $code"};if($code -in 3010,1641){$script:reboot=$true}
}
# Only package-level removal. Internal MSI records are inventory, never uninstall commands.
function PackageEntry($a){
    if(-not $a.DisplayName -or $a.SystemComponent -eq 1 -or $a.ParentKeyName -or $a.ParentDisplayName){return $false}
    if(ProductCode $a){return $false}
    $name=[string]$a.DisplayName
    if($name -match '(?i)Single SetupPackage|Base Package|Tagging Package|Licensing Module|Configurator Module|Software Management|\s-\s|\b(Update|Hotfix|Patch|HSP|Component)\b'){return $false}
    return ($name -match '(?i)^(?:(?:Siemens|SIMATIC|SINAMICS)\s+)*(?:Totally Integrated Automation Portal|TIA Portal|STEP\s*7|WinCC|S7[- ]?PLCSIM|Startdrive|TIA Administrator|Automation License Manager)(?:\s|$)')
}
function ExplicitRemovalEntry($a){
    if(-not(PackageEntry $a)){return}
    # Preserve the vendor's recorded uninstall command, never infer switches.
    $parts=Exe $a.UninstallString;$exe=$parts[0];$arg=$parts[1]
    if(-not $exe -or $exe -notmatch '^[A-Za-z]:\\' -or $exe -notmatch '\.exe$'){return}
    if($arg -notmatch '(?i)(?:^|\s)(?:/uninstall|/remove|--uninstall|--remove|REMOVE=ALL)(?:\s|$)'){return}
    if($arg -match '(?i)(?:^|\s)(?:/install|/repair|/modify|INSTALL=ALL)(?:\s|$)'){return}
    if(-not(Test-Path -LiteralPath $exe -PathType Leaf) -or -not(Plain $exe) -or -not(SignedBy $exe $vendor)){return}
    [pscustomobject]@{Name=$a.DisplayName;Exe=$exe;Args=$arg;Key=($exe+' '+$arg)}
}
function AssertInstallerIdle {
    # An idle Windows Installer service is normal. Never terminate an active transaction.
    if(Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\InProgress'){throw 'Windows Installer 仍存在安装事务；请关闭正在运行的安装界面，必要时重启后再运行。'}
}
function ProductSnapshot {
    $a=@(Inventory);$m=@(MsiInventory)
    $ids=@(foreach($x in $a){$code=ProductCode $x;if($code){'MSI:'+ $code.ToUpperInvariant()}else{'ARP:'+ $x.PSPath}};foreach($x in $m){if($x.Code){'MSI:'+ $x.Code.ToUpperInvariant()}else{'MSIKEY:'+ $x.Sid+'\'+$x.Packed}})
    [pscustomobject]@{Products=$a;Msi=$m;Ids=@($ids | Sort-Object -Unique)}
}
function ShowExistingSetupErrors {
    $dirs=@((Join-Path $env:ProgramData 'Siemens\Automation\Logfiles\Setup'));if($env:autinstlog){$dirs+=$env:autinstlog}
    foreach($dir in $dirs | Sort-Object -Unique){if(-not(Test-Path -LiteralPath $dir -PathType Container)){continue};try{
        $f=@(Get-ChildItem -LiteralPath $dir -File -ErrorAction Stop | Where-Object {$_.Extension -in '.log','.txt'} | Sort-Object LastWriteTime -Descending | Select-Object -First 3)
        foreach($x in $f){$hits=@(Get-Content -LiteralPath $x.FullName -Tail 400 -ErrorAction Stop | Select-String -Pattern '1603|1602|Return value 3|shared component|\bERROR\b|\bFAIL(?:ED)?\b' | Select-Object -Last 5);if($hits.Count){Write-Host "[现有日志] $($x.FullName)" -ForegroundColor Yellow;foreach($h in $hits){Write-Host $h.Line}}}
    }catch{Write-Host "[WARN] 无法读取现有安装日志：$($_.Exception.Message)" -ForegroundColor Yellow}}
}
function InvokeSuiteRemoval {
    $before=ProductSnapshot
    if(-not $before.Ids.Count){return}
    AssertInstallerIdle
    $attempted=@{}
    # An exact, signed, explicitly uninstalling package command may be launched once.
    # Do not use hidden components, raw MSI, maintenance/repair commands, or unknown EXEs.
    $entries=@(foreach($a in $before.Products){ExplicitRemovalEntry $a})
    $entries=@($entries | Sort-Object @{Expression={if($_.Name -match 'License Manager|TIA Administrator'){3}elseif($_.Name -match 'Startdrive|PLCSIM|WinCC Runtime'){0}else{1}}},Name)
    foreach($entry in $entries){
        if($attempted.ContainsKey($entry.Key)){continue}
        $live=ProductSnapshot
        if(-not @($live.Products | Where-Object {$_.DisplayName -eq $entry.Name}).Count){continue}
        # Do not remove management/licensing infrastructure while engineering suites remain.
        if($entry.Name -match 'License Manager|TIA Administrator' -and @($live.Products | Where-Object {$_.DisplayName -notmatch 'License Manager|TIA Administrator'}).Count){continue}
        AssertInstallerIdle
        $attempted[$entry.Key]=$true
        Info "[卸载套件] $($entry.Name)"
        $proc=Start-Process -FilePath $entry.Exe -ArgumentList $entry.Args -WorkingDirectory (Split-Path $entry.Exe -Parent) -Wait -PassThru
        if($proc.ExitCode -in 3010,1641){$script:reboot=$true;return}
        if($proc.ExitCode -eq 1602){throw '官方卸载已取消；未执行深度删除。'}
        if($proc.ExitCode -ne 0){Write-Host "[WARN] 套件卸载退出码 $($proc.ExitCode)；不再重复调用。" -ForegroundColor Yellow;ShowExistingSetupErrors;break}
        $after=ProductSnapshot
        if(-not @($live.Ids | Where-Object {$_ -notin $after.Ids}).Count){Write-Host '[WARN] 套件退出但安装记录未减少，改用官方交互卸载。' -ForegroundColor Yellow;break}
    }
    # V17 manual explicitly documents the control panel and Start.exe GUI route.
    # No guessed V17 silent switches. User selects Uninstall in the official wizard.
    $live=ProductSnapshot
    if(-not $live.Ids.Count){return}
    while($live.Ids.Count){
    Info '========== 官方套件卸载 =========='
    Write-Host '内部 MSI 仅用于检查，不逐个强制卸载。'
    Write-Host '请在官方界面选择“卸载”，不要选择安装或修复。先卸载 WinCC Runtime、Startdrive、PLCSIM 等套件，再卸载 STEP 7/WinCC 主套件，最后处理 TIA Administrator 和授权管理器。'
    Write-Host '可输入原版安装介质中 Start.exe 的完整路径；直接回车打开 Windows 程序和功能。输入 q 停止。'
    $source=(Read-Host '安装介质路径').Trim().Trim('"')
    if($source -ieq 'q'){throw '用户停止卸载，未执行深度删除。'}
    if($source){
        $source=[IO.Path]::GetFullPath($source)
        if(Test-Path -LiteralPath $source -PathType Container){$source=Join-Path $source 'Start.exe'}
        if((Split-Path $source -Leaf) -ine 'Start.exe' -or -not(Test-Path -LiteralPath $source -PathType Leaf) -or -not(Plain $source) -or -not(SignedBy $source $vendor)){throw '请选择签名有效的西门子原版 Start.exe，不要选择内部组件 Setup.exe。'}
        AssertInstallerIdle
        $proc=Start-Process -FilePath $source -WorkingDirectory (Split-Path $source -Parent) -Wait -PassThru
        if($proc.ExitCode -in 3010,1641){$script:reboot=$true;return}
        if($proc.ExitCode -ne 0){ShowExistingSetupErrors;throw "官方安装介质退出码 $($proc.ExitCode)；不继续深度删除。"}
    }else{
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\control.exe') -ArgumentList 'appwiz.cpl'
    }
    $answer=(Read-Host '完成官方卸载并关闭所有安装窗口后按回车复查；输入 q 停止').Trim()
    if($answer -ieq 'q'){throw '用户停止卸载，未执行深度删除。'}
    AssertInstallerIdle
    $after=ProductSnapshot
    if($after.Ids.Count){
        $removed=@($live.Ids | Where-Object {$_ -notin $after.Ids}).Count
        Write-Host "[INFO] 本次减少 $removed 个安装标识，仍有 $($after.Ids.Count) 个。" -ForegroundColor Yellow
        foreach($n in @($after.Products | ForEach-Object {$_.DisplayName}; $after.Msi | ForEach-Object {$_.Name}) | Sort-Object -Unique){Write-Host "[剩余安装项] $n" -ForegroundColor Yellow}
        ShowExistingSetupErrors
        if(-not $removed){throw '官方卸载未减少安装记录，停止清理。若安装损坏，请使用匹配的原版安装介质修复后再卸载。'}
        $live=$after
        continue
    }
    break
    }
    Good '已验证软件及 MSI 安装记录均已移除'
}
function IsDenied($record){
    $e=$record.Exception.GetBaseException();return ($e -is [UnauthorizedAccessException] -or $e -is [Security.SecurityException] -or ($e.HResult -band 0xffff) -eq 5)
}
function DeleteRegistry($data){
    $b=OpenHive $data.D $true
    try{
        if($null -ne $data.Value){
            $k=$b.OpenSubKey($data.Path,$true);if($k){try{$k.DeleteValue($data.Value,$false)}finally{$k.Dispose()}}
        }else{
            try{[TiaNative]::DeleteRegistryTree($b,$data.Path,$false)}catch{
                if(-not (IsDenied $_)){throw}
                # Take ownership only of an explicitly matched vendor tree or identified class key, never a shared parent.
                $prefix=[string]$data.D.Prefix
                $vendorTree=$false
                foreach($n in 'Siemens','SIMATIC','SINAMICS','WOW6432Node\Siemens','WOW6432Node\SIMATIC','WOW6432Node\SINAMICS'){
                    if($data.Path -ieq ($prefix+$n)){$vendorTree=$true;break}
                }
                $classPrefix=$prefix+'Classes\';if($data.D.ClassesOnly){$classPrefix=''}
                $classKey=$false
                if($data.Path.StartsWith($classPrefix,[StringComparison]::OrdinalIgnoreCase)){
                    $tail=$data.Path.Substring($classPrefix.Length)
                    $classKey=($tail -match '^(?:CLSID|AppID|TypeLib)\\\{[0-9A-Fa-f-]{36}\}$' -or ($tail -match '^[A-Za-z0-9_.-]+$' -and ($tail -match $vendor -or $tail -match $product)))
                }
                if(-not ($vendorTree -or $classKey)){throw}
                Write-Host "[权限修复] $($data.D.Label)\$($data.Path)" -ForegroundColor Yellow
                [TiaNative]::DeleteRegistryTree($b,$data.Path,$true)
            }
        }
        if($null -eq $data.Value){
            if([TiaNative]::RegistryTreeExists($b,$data.Path)){throw '删除后注册表项仍存在'}
        }else{
            $check=$b.OpenSubKey($data.Path)
            if($check){try{if($data.Value -in $check.GetValueNames()){throw '删除后注册表项仍存在'}}finally{$check.Dispose()}}
        }
    }finally{$b.Dispose()}
}
function DeferFile($p){
    if($p -in $script:deferredPaths){return}
    if(-not [TiaNative]::MoveFileEx($p,[NullString]::Value,4)){throw "重启删除登记失败：$([Runtime.InteropServices.Marshal]::GetLastWin32Error())"}
    $script:deferredPaths+= $p;$script:reboot=$true;Write-Host "[重启后删除] $p" -ForegroundColor Yellow
}
function GrantFileAccess($p,[bool]$directory){
    if(-not (Owned $p) -or -not (Plain $p) -or (Under $PSCommandPath $p)){throw '拒绝修改非目标路径或链接权限'}
    Write-Host "[权限修复] $p" -ForegroundColor Yellow
    & (Join-Path $env:SystemRoot 'System32\takeown.exe') /F $p /A | Out-Null
    if($LASTEXITCODE -ne 0){throw "takeown 失败：$LASTEXITCODE"}
    if($directory){$acl=New-Object Security.AccessControl.DirectorySecurity}else{$acl=New-Object Security.AccessControl.FileSecurity}
    $acl.SetAccessRuleProtection($true,$false)
    foreach($sid in @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value,'S-1-5-32-544','S-1-5-18') | Sort-Object -Unique){
        $id=New-Object Security.Principal.SecurityIdentifier($sid)
        $rule=New-Object Security.AccessControl.FileSystemAccessRule($id,'FullControl','None','None','Allow')
        $acl.AddAccessRule($rule)
    }
    if($directory){[IO.Directory]::SetAccessControl($p,$acl)}else{[IO.File]::SetAccessControl($p,$acl)}
}
function DeleteFileNode($p,$i){
    if($i.PSIsContainer){
        $attributes=[IO.File]::GetAttributes($p)
        if($attributes -band [IO.FileAttributes]::ReadOnly){[IO.File]::SetAttributes($p,($attributes -band (-bnot [int][IO.FileAttributes]::ReadOnly)))}
        [IO.Directory]::Delete($p,$false)
    }else{Remove-Item -LiteralPath $p -Force -ErrorAction Stop}
}
function RemoveTree($p){
    if(-not (Owned $p) -or (Under $PSCommandPath $p)){throw '拒绝删除非目标路径或正在运行的工具'}
    $parent=Split-Path $p -Parent;if(-not (Plain $parent)){throw '父路径包含重解析点'}
    try{$i=Get-Item -LiteralPath $p -Force -ErrorAction Stop}catch [System.Management.Automation.ItemNotFoundException]{return $true}
    if($i.Attributes -band [IO.FileAttributes]::ReparsePoint){
        # Delete the link itself, never enumerate or modify its target.
        if($i.PSIsContainer){[IO.Directory]::Delete($p,$false)}else{[IO.File]::Delete($p)}
        if(Test-Path -LiteralPath $p){throw '链接删除后仍存在'};return $true
    }
    if($i.PSIsContainer){
        try{$children=@(Get-ChildItem -LiteralPath $p -Force -ErrorAction Stop)}catch{if(-not (IsDenied $_)){throw};GrantFileAccess $p $true;$children=@(Get-ChildItem -LiteralPath $p -Force -ErrorAction Stop)}
        $clean=$true
        foreach($c in $children){try{if(-not (RemoveTree $c.FullName)){$clean=$false}}catch{Fail "$($c.FullName): $_";$clean=$false}}
        if(-not $clean){return $false}
    }
    try{
        DeleteFileNode $p $i
    }catch{
        $err=$_
        if(IsDenied $err){
            GrantFileAccess $p ([bool]$i.PSIsContainer)
            try{DeleteFileNode $p $i;if(Test-Path -LiteralPath $p){throw '删除后路径仍存在'};return $true}catch{$err=$_}
        }
        # A directory with deferred children must be removed after the children at reboot.
        $fileErrorCode=($err.Exception.GetBaseException().HResult -band 0xffff)
        if($fileErrorCode -notin 5,32,33,145){throw $err}
        if($fileErrorCode -eq 145 -and -not @($script:deferredPaths | Where-Object {Under $_ $p}).Count){throw $err}
        DeferFile $p;return $true
    }
    if(Test-Path -LiteralPath $p){throw '删除后路径仍存在'}
    return $true
}
function RemoveSql($d){
    # Locate the signed SQL Server Setup Bootstrap matching the instance's major version.
    $major=($d.Id -replace '^MSSQL(\d+).*','$1');if($major -notmatch '^\d+$'){throw '无法识别 SQL 实例版本'};$setup=$null
    foreach($base in @($env:ProgramFiles,${env:ProgramFiles(x86)})){$dir=Join-Path $base ('Microsoft SQL Server\'+$major+'0\Setup Bootstrap');if(Test-Path $dir){$setup=Get-ChildItem -LiteralPath $dir -Filter setup.exe -File -Recurse | Where-Object {SignedBy $_.FullName 'Microsoft'} | Select-Object -First 1;if($setup){break}}}
    if(-not $setup){throw '缺少匹配的 SQL Server 安装介质；未直接删除数据库服务'}
    $p=Start-Process $setup.FullName -ArgumentList ('/ACTION=Uninstall /FEATURES=SQLENGINE /INSTANCENAME='+$d.Name+' /QUIET /INDICATEPROGRESS') -Wait -PassThru;if($p.ExitCode -in 3010,1641){$script:reboot=$true}elseif($p.ExitCode -ne 0){throw "SQL Setup $($p.ExitCode)"}
}
function Apply($a){$d=$a.Data;switch($a.Kind){
    'Reg' {DeleteRegistry $d}
    'Process' {$p=Get-CimInstance Win32_Process -Filter "ProcessId=$($d.ProcessId)";if($p -and $p.ExecutablePath -eq $d.ExecutablePath -and $p.CreationDate -eq $d.CreationDate){Stop-Process -Id $d.ProcessId -Force}}
    'Product' {throw '套件安装项必须由官方卸载阶段处理'}
    'Msi' {throw '内部 MSI 禁止单独调用'}
    'Service' {if($d.Name -match '^(MSSQL|SQLAgent|SQLTELEMETRY|MSSQLFDLauncher)\$'){throw 'SQL 实例服务由 SQL Setup 卸载'};$s=Get-Service -Name $d.Name -ErrorAction SilentlyContinue;if($s){if($s.Status -ne 'Stopped'){Stop-Service -Name $d.Name -Force};Native sc.exe @('delete',$d.Name) @(0,1060,1072)}}
    'KernelService' {if($d.StartMode -in 'Boot','System'){throw '启动级驱动需通过驱动包卸载，不强制删除'};if(Get-Service -Name $d.Name -ErrorAction SilentlyContinue){Native sc.exe @('delete',$d.Name) @(0,1060,1072);$script:reboot=$true}}
    'Driver' {if(@(Get-WindowsDriver -Online | Where-Object {$_.Driver -eq $d.Driver -and $_.ProviderName -match $vendor}).Count){Native pnputil.exe @('/delete-driver',$d.Driver,'/uninstall','/force') @(0,3010,1641)}}
    'Device' {if(@(Get-PnpDevice -InstanceId $d.DeviceID -ErrorAction SilentlyContinue).Count){Native pnputil.exe @('/remove-device',$d.DeviceID) @(0,3010,1641)}}
    'Adapter' {$n=Get-CimInstance Win32_NetworkAdapter | Where-Object {$_.GUID -eq ('{'+([string]$d.InterfaceGuid).Trim('{}')+'}') -and $_.PNPDeviceID};if($n){foreach($x in $n){Native pnputil.exe @('/remove-device',$x.PNPDeviceID) @(0,3010,1641)}}elseif(Get-NetAdapter -Name $d.Name -IncludeHidden -ErrorAction SilentlyContinue){throw '找不到网卡设备实例 ID'}}
    'Binding' {Native netcfg.exe @('-u',$d.ComponentID) @(0,3010)}
    'Task' {Unregister-ScheduledTask -TaskName $d.TaskName -TaskPath $d.TaskPath -Confirm:$false}
    'Firewall' {Remove-NetFirewallRule -Name $d -PolicyStore PersistentStore}
    'Path' {$old=[Environment]::GetEnvironmentVariable('Path',$d.Scope);if($old){$new=($old.Split(';') | Where-Object {$_ -ne $d.Value}) -join ';';[Environment]::SetEnvironmentVariable('Path',$new,$d.Scope)}}
    'Env' {[Environment]::SetEnvironmentVariable($d.Key,$null,$d.Scope)}
    'Link' {if((Test-Path -LiteralPath $d) -and (Plain $d)){Remove-Item -LiteralPath $d -Force}}
    'Group' {Remove-LocalGroup -Name $d}
    'Sql' {RemoveSql $d}
    'IisSite' {Native (Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe') @('delete','site',('/site.name:'+$d))}
    'IisVdir' {$cmd=Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe';$existing=& $cmd list vdir ('/vdir.name:'+$d.Name) /text:VDIR.NAME;if($LASTEXITCODE -ne 0){throw '无法核实 IIS 虚拟目录'};if(-not $existing){return};if($d.Name -notmatch '/$'){Native (Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe') @('delete','vdir',('/vdir.name:'+$d.Name))}else{throw 'IIS 根虚拟目录需由所属站点或应用卸载'}}
    'IisPool' {Native (Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe') @('delete','apppool',('/apppool.name:'+$d))}
    'Directory' {if(Test-Path -LiteralPath $d){if(-not(Plain $d)){throw '路径包含重解析点'};if(-not(RemoveTree $d)){throw '目录内仍有删除失败项目'}}}
}}
function RegisterResume {
    # Resume under the same administrator at next logon, not SYSTEM or an untrusted temp directory.
    if($script:resumeCount -ge 3){throw '已达到自动续跑次数上限，请手动复查'};if(Test-Path -LiteralPath $stateDir){if(-not(Plain $stateDir)){throw '续跑目录不安全'};foreach($f in Get-ChildItem -LiteralPath $stateDir -Force){if($f.Attributes -band [IO.FileAttributes]::ReparsePoint){throw '续跑目录包含链接'}}}else{[void](New-Item -Path $stateDir -ItemType Directory)}
    $acl=New-Object Security.AccessControl.DirectorySecurity;$acl.SetAccessRuleProtection($true,$false)
    foreach($sid in 'S-1-5-18','S-1-5-32-544'){$id=New-Object Security.Principal.SecurityIdentifier($sid);$rule=New-Object Security.AccessControl.FileSystemAccessRule($id,'FullControl','ContainerInherit,ObjectInherit','None','Allow');$acl.AddAccessRule($rule)};Set-Acl -LiteralPath $stateDir -AclObject $acl
    $dest=Join-Path $stateDir 'Cleaner.ps1';foreach($n in 'Cleaner.ps1','roots.json'){ $f=Join-Path $stateDir $n;if(Test-Path -LiteralPath $f){if(-not (Plain $f) -or -not (Test-Path -LiteralPath $f -PathType Leaf)){throw '续跑文件不安全'}}};if($PSCommandPath -ne $dest){Copy-Item -LiteralPath $PSCommandPath -Destination $dest -Force};@{Roots=@($script:roots);Attempt=($script:resumeCount+1)} | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $stateDir 'roots.json') -Encoding UTF8
    $user=[Security.Principal.WindowsIdentity]::GetCurrent().Name;$act=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument ('-NoProfile -ExecutionPolicy Bypass -File "'+$dest+'" -Resume');$trig=New-ScheduledTaskTrigger -AtLogOn -User $user;$principal=New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $taskName -Action $act -Trigger $trig -Principal $principal -Force | Out-Null
    Write-Host '重启并登录同一管理员账户后自动继续清理。' -ForegroundColor Yellow
}
function RemoveResume {
    if(Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue){Unregister-ScheduledTask -TaskName $taskName -Confirm:$false}
    if((Test-Path -LiteralPath $stateDir) -and (Plain $stateDir)){foreach($n in 'Cleaner.ps1','roots.json'){$p=Join-Path $stateDir $n;if(Test-Path -LiteralPath $p){Remove-Item -LiteralPath $p -Force}};if(-not @(Get-ChildItem -LiteralPath $stateDir -Force).Count){Remove-Item -LiteralPath $stateDir -Force}}
}
try {
    $Host.UI.RawUI.WindowTitle='TIA Portal V17 Cleaner'
    Info 'TIA Portal V17 Cleaner';Write-Host 'Author: XLiaovo';Write-Host 'GitHub: https://github.com/XLiaovo';Write-Host '';Write-Host '==========================';Write-Host 'Starlight Tenderness Joy';Write-Host '==========================';Write-Host ''
    Info '========== 环境预检 =========='
    Write-Host '[PASS] 管理员权限' -ForegroundColor Green
    $os=Get-CimInstance Win32_OperatingSystem;if($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 19041 -or -not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64'){throw '需要 Windows 10 2004 或更新版本 / Windows 11 x64'};Write-Host "[PASS] $($os.Caption) ($($os.BuildNumber) x64)" -ForegroundColor Green
    if($PSVersionTable.PSVersion -lt [version]'5.1'){throw '需要 PowerShell 5.1'};Write-Host "[PASS] PowerShell $($PSVersionTable.PSVersion)" -ForegroundColor Green
    foreach($v in 'Registry32','Registry64'){$k=[Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$v);try{$s=$k.OpenSubKey('SOFTWARE');if(-not $s){throw '注册表不可读'};$s.Dispose()}finally{$k.Dispose()}};Write-Host '[PASS] 注册表访问' -ForegroundColor Green
    $svc=Get-CimInstance Win32_Service -Filter "Name='msiserver'";if(-not $svc -or $svc.StartMode -eq 'Disabled'){throw 'Windows Installer 不可用'};Write-Host '[PASS] Windows Installer' -ForegroundColor Green
    if($Resume){$state=Join-Path $stateDir 'roots.json';if($PSCommandPath -ne (Join-Path $stateDir 'Cleaner.ps1') -or -not(Plain $stateDir) -or -not(Test-Path $state)){throw '无有效续跑状态'};$saved=Get-Content -LiteralPath $state -Raw | ConvertFrom-Json;$script:resumeCount=[int]$saved.Attempt;$script:profiles=@(Get-CimInstance Win32_UserProfile | Where-Object {-not $_.Special -and $_.LocalPath});foreach($r in @($saved.Roots)){AddRoot $r -Recorded};if(Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue){Unregister-ScheduledTask -TaskName $taskName -Confirm:$false}}
    DiscoverRoots
    if(@($script:profiles | Where-Object {-not $_.Loaded -and (Split-Path $_.LocalPath -Leaf) -ieq 'CodexSandboxOffline'}).Count){Write-Host '[INFO] 跳过 CodexSandboxOffline 的离线用户注册表。'}
    Info '========== 全面扫描 =========='
    $plan=@(Scan)
    if($script:scanErrors.Count){throw '扫描存在异常，未执行清理'}
    if(-not $plan.Count){if($script:offlineHiveWarnings.Count){Write-Host '[WARN] 已成功扫描的范围内未发现残留；仍有离线用户注册表未能读取。' -ForegroundColor Yellow}else{Good '未发现当前规则可识别的残留'};if($Resume){RemoveResume};return}
    Info '========== 发现项目 =========='
    foreach($a in $plan | Where-Object {$_.Kind -notin 'Reg','Msi'}){Write-Host "[$($a.Kind)] $($a.Name)"}
    foreach($kind in 'Reg','Msi'){$n=@($plan | Where-Object Kind -eq $kind).Count;if($n){Write-Host "[$kind] $n 项（已纳入清单）"}}
    Write-Host "发现 $($plan.Count) 个候选项。" -ForegroundColor Cyan
    if($script:offlineHiveWarnings.Count){Write-Host '[WARN] 无法读取的离线用户注册表不参与删除；其余已扫描项目可以继续处理。' -ForegroundColor Yellow}
    if(-not $Resume -and (Read-Host '确认卸载及清理？ [y/N]').Trim() -ine 'y'){Write-Host '已取消。';return}
    AssertInstallerIdle
    # Disable a stale scheduled resume from previous versions only after user approval.
    if(Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue){Unregister-ScheduledTask -TaskName $taskName -Confirm:$false}
    Info '========== 执行卸载 =========='
    # Let official setup stop its own services/processes; premature removal can cause MSI repair.
    InvokeSuiteRemoval
    if($script:reboot){Write-Host '[WARN] 官方卸载需要重启；重启后重新运行本工具继续，不会自动调用内部 MSI。' -ForegroundColor Yellow;return}
    $offline=@();if(@($plan | Where-Object Kind -eq 'OfflineProduct').Count){$offline=@(RegistryPlan | Where-Object Kind -eq 'OfflineProduct')};if($offline.Count){foreach($a in $offline){Fail "其他账户安装项：$($a.Name)，需登录所属账户完成卸载"};throw '仍有其他用户安装项，未破坏其安装数据'}
    $remaining=@(Inventory);$msiRemain=@(MsiInventory)
    if($remaining.Count -or $msiRemain.Count){foreach($a in $remaining){Fail "安装记录仍存在：$($a.DisplayName)"};foreach($m in $msiRemain){Fail "MSI 仍存在：$($m.Name) $($m.Code)"};throw '原卸载未完成；保留安装所需文件，避免进一步损坏 MSI。'}
    Info '========== 深度清理 =========='
    # Re-scan after vendor uninstallers; retained roots keep path matching stable.
    DiscoverRoots;$plan=@(Scan);if($script:scanErrors.Count){throw '卸载后扫描异常，停止残留删除'}
    if(@($plan | Where-Object {$_.Kind -in 'Product','Msi','OfflineProduct'}).Count){throw '复查仍有安装记录，停止残留删除。'}
    foreach($kind in 'Process','Sql','IisSite','IisVdir','IisPool','Task','Firewall','Binding','Device','Adapter','Driver','KernelService','Service','Reg','Path','Env','Link','Group','Directory'){
        foreach($a in $plan | Where-Object Kind -eq $kind){Run $a.Name {Apply $a}}
    }
    Info '========== 清理后复查 =========='
    $left=@(Scan);if($script:reboot){try{RegisterResume}catch{Fail "重启续跑登记失败：$_"}}
    foreach($a in $left){Write-Host "[剩余] $($a.Name)" -ForegroundColor Yellow}
    if($left.Count -or $script:scanErrors.Count -or $script:failures.Count -or $script:reboot){Write-Host '[FAIL] 仍有残留、失败项或待重启项目。' -ForegroundColor Red}elseif($script:offlineHiveWarnings.Count){Write-Host '[WARN] 已扫描的目标项目清理完毕；离线用户注册表未能验证，不计为全部完成。' -ForegroundColor Yellow;if($Resume -or (Test-Path -LiteralPath $stateDir)){RemoveResume}}else{Good '当前扫描范围内全部清理完成。';if($Resume -or (Test-Path -LiteralPath $stateDir)){RemoveResume}}
} catch {Write-Host "[FAIL] $($_.Exception.Message)" -ForegroundColor Red}finally{Write-Host ''; $null=Read-Host '按回车退出'}
