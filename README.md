# Pagefile Hiberfile Minimizer

Safely minimizes C: pagefile and hibernation-file footprint without deleting user data.

Default behavior:

- Disables Windows automatic pagefile management.
- Caps `C:\pagefile.sys` at `8192 10240` MB.
- Preserves an already disabled hibernation state, which keeps `C:\hiberfil.sys` at zero bytes.
- If hibernation is already enabled, keeps full hibernate capability and sets the hiberfile to Windows' minimum full size, `40%`.
- Does not force a reboot unless `-RebootNow` is passed.
- Existing live `C:\pagefile.sys` allocations are shrunk by Windows at reboot; the tool configures the cap immediately and reports whether reboot is required.

Run:

```powershell
.\bin\PagefileHiberfileMinimizer.exe
```

Optional:

```powershell
.\bin\PagefileHiberfileMinimizer.exe -RebootNow
.\bin\PagefileHiberfileMinimizer.exe -HibernationMode AllowReducedHiberfile
```

`AllowReducedHiberfile` is smaller, but Windows says reduced hiberfiles only support hiberboot. The default preserves full hibernate capability when hibernation is enabled.
