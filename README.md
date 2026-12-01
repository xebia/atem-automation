# ATEM still uploads

The `ATEM Upload Studio Stills` scheduled task runs one minute after the
configured Windows user signs in. It uploads PNGs named `setup_1.<slot>.png`
to the corresponding still slot: for example, `setup_1.12.png` goes to slot
12. Gaps are allowed; slots without a matching image are left unchanged.
Other filenames are ignored. Images numbered beyond the switcher's available
slots are skipped and reported. Duplicate slot numbers and slot 0 are errors.
Existing stills in matching slots are replaced on every run; a still currently
in use can change the live output.

Edit `atem-settings.txt` to set `ATEM_ADDRESS` and `IMAGE_FOLDER`. Values are
literal, unquoted text; blank lines and lines beginning with `#` are allowed.
Keep the settings file next to the script. The switcher must be reachable and
in a 3840x2160 video mode, and matching PNGs must be available locally at
that resolution. ATEM Software Control and its SDK must remain installed.
Connection attempts are retried for approximately two minutes. Progress,
skipped images, errors, and final status are recorded in
`%LOCALAPPDATA%\AtemAutomation\upload.log`.

To check the connection, video mode, and current slot names without uploading:

```powershell
& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -MTA -ExecutionPolicy Bypass -File "C:\git\atem-automation\Upload-AtemStills.ps1" -CheckOnly
```

Manage or disable the task in Windows Task Scheduler. Keep the scripts in
this folder because the scheduled task runs them from here.
