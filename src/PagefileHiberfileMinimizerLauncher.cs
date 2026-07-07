using System;
using System.Diagnostics;
using System.IO;
using System.Security.Principal;

internal static class PagefileHiberfileMinimizerLauncher
{
    private static int Main(string[] args)
    {
        string exePath = Process.GetCurrentProcess().MainModule.FileName;
        string root = Directory.GetParent(Directory.GetParent(exePath).FullName).FullName;
        string script = Path.Combine(root, "src", "Minimize-PageFileHiberFile.ps1");
        if (!File.Exists(script))
        {
            Console.Error.WriteLine("Missing script: " + script);
            return 2;
        }

        if (!IsAdministrator())
        {
            var elevate = new ProcessStartInfo
            {
                FileName = exePath,
                Arguments = JoinArguments(args),
                Verb = "runas",
                UseShellExecute = true
            };
            Process.Start(elevate);
            return 0;
        }

        string powershell = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.Windows),
            "System32",
            "WindowsPowerShell",
            "v1.0",
            "powershell.exe");

        string psArgs = "-NoProfile -ExecutionPolicy Bypass -File " + Quote(script);
        if (args.Length > 0)
        {
            psArgs += " " + JoinArguments(args);
        }

        var start = new ProcessStartInfo
        {
            FileName = powershell,
            Arguments = psArgs,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };

        using (var process = Process.Start(start))
        {
            process.OutputDataReceived += (sender, eventArgs) => { if (eventArgs.Data != null) Console.Out.WriteLine(eventArgs.Data); };
            process.ErrorDataReceived += (sender, eventArgs) => { if (eventArgs.Data != null) Console.Error.WriteLine(eventArgs.Data); };
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    private static bool IsAdministrator()
    {
        using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
        {
            WindowsPrincipal principal = new WindowsPrincipal(identity);
            return principal.IsInRole(WindowsBuiltInRole.Administrator);
        }
    }

    private static string JoinArguments(string[] args)
    {
        string[] quoted = new string[args.Length];
        for (int i = 0; i < args.Length; i++)
        {
            quoted[i] = Quote(args[i]);
        }
        return string.Join(" ", quoted);
    }

    private static string Quote(string value)
    {
        if (value == null)
        {
            return "\"\"";
        }
        return "\"" + value.Replace("\"", "\\\"") + "\"";
    }
}
