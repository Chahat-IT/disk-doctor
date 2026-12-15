DISK DOCTOR - how to use

1. Extract this zip to any folder (for example your Desktop).
2. Double-click "Start Disk Doctor.bat" and click Yes on the Windows admin prompt.
3. Pick a drive (C, D, E, F) and click "Scan drive". C: with 350 GB takes about 1 to 5 minutes.

Tabs:
- Biggest folders: double-click to go deeper, Backspace or "Up one level" to go back.
- Biggest files: top 300 files with a note on what each big system file is.
- File types: which kinds of files (videos, .zip, .iso...) take the most space.
- RAM usage: which programs use the most memory, with End program.
- Scheduled tasks: every task that runs on its own, what it runs, when, as which
  account, who signed the program, and where the task is stored. Each one gets a
  verdict (Danger / Suspicious / Check / OK / Microsoft) with the reasons listed.
  Click a task to see full details at the bottom.
    * Disable / Enable: safe way to stop a task (easy to undo).
    * Delete task: saves a backup first, then deletes it.
    * Delete task + quarantine its files: also moves the program/script it runs
      into Documents\Disk Doctor\Quarantine so it can no longer run.
    * Scan files with Defender / Look up on VirusTotal: get a real malware verdict.
    * Deep scan (Defender Offline): restarts the PC and removes malware that hides.
    * Restore a deleted task...: puts a task back from its backup.
  Normal Windows tasks signed by Microsoft cannot be deleted from here (you can
  disable them). The verdict is based on warning signs, not an antivirus engine,
  so scan anything red or orange with Defender before you decide.
- Clean up: Check sizes, tick items, Clean selected.

Right-click any folder or file to open it, copy its path or delete it.
Windows folders and system files are protected from deletion.
Task backups and quarantined files are kept in Documents\Disk Doctor.

If Windows shows "Windows protected your PC", click More info > Run anyway.
