Set shell = CreateObject("WScript.Shell")
Set files = CreateObject("Scripting.FileSystemObject")
scriptPath = files.BuildPath(files.GetParentFolderName(WScript.ScriptFullName), "Watch.ps1")
WScript.Quit shell.Run(Chr(34) & WScript.Arguments(0) & Chr(34) & " -NoLogo -NoProfile -NonInteractive -File " & Chr(34) & scriptPath & Chr(34), 0, True)
