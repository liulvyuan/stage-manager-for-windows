' Single-instance guard: skip launching if this widget is already running (in any Windows session).
Function IsRunning(key, req, exclude)
  Dim svc, ps, p, c
  IsRunning = False
  On Error Resume Next
  Set svc = GetObject("winmgmts:\\.\root\cimv2")
  Set ps = svc.ExecQuery("Select CommandLine from Win32_Process Where Name='powershell.exe'")
  For Each p In ps
    c = p.CommandLine
    If Not IsNull(c) Then
      If InStr(1, c, key, 1) > 0 Then
        If (req = "" Or InStr(1, c, req, 1) > 0) And (exclude = "" Or InStr(1, c, exclude, 1) = 0) Then IsRunning = True
      End If
    End If
  Next
End Function
If IsRunning("lyrics-bar.ps1", "-Player qq", "") Then WScript.Quit 0
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
sh.Run "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & scriptDir & "\lyrics-bar.ps1"" -Player qq", 0, False
