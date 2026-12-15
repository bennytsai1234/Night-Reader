# 指定 ANDROID_SERIAL 後，僅在錄製期間讓該模擬器自行要求的計時精度生效。
param([Parameter(Mandatory)][scriptblock] $Record)

if ($env:ANDROID_SERIAL -notmatch '^emulator-(\d+)$') {
    throw '請指定本機 Android 模擬器的 ANDROID_SERIAL'
}
$port = $Matches[1]
$instances = @(Get-CimInstance Win32_Process -Filter "Name LIKE 'qemu-system-%'" |
    Where-Object { $_.CommandLine -match "(?:^|\s)-port\s+$port(?:\s|$)" })
if ($instances.Count -ne 1) {
    throw '找不到唯一對應的模擬器，請用 -port 指定模擬器通訊埠'
}
if (-not ('ReaderEmulatorTimer' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class ReaderEmulatorTimer {
    const int ProcessPowerThrottling = 4;
    public const int IgnoreTimerResolution = 4;

    [StructLayout(LayoutKind.Sequential)]
    public struct Policy { public int version, control, state; }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetProcessInformation(IntPtr process, int info, ref Policy data, int size);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetProcessInformation(IntPtr process, int info, ref Policy data, int size);

    public static Policy Read(IntPtr process) {
        var data = new Policy {version = 1};
        if (!GetProcessInformation(process, ProcessPowerThrottling, ref data, Marshal.SizeOf(data)))
            throw new System.ComponentModel.Win32Exception();
        return data;
    }

    public static void Set(IntPtr process, int control, int state) {
        var data = new Policy {version = 1, control = control, state = state};
        if (!SetProcessInformation(process, ProcessPowerThrottling, ref data, Marshal.SizeOf(data)))
            throw new System.ComponentModel.Win32Exception();
    }
}
'@
}

$emulatorProcess = Get-Process -Id $instances[0].ProcessId -ErrorAction Stop
$initial = [ReaderEmulatorTimer]::Read($emulatorProcess.Handle)
$flag = [ReaderEmulatorTimer]::IgnoreTimerResolution
$state = $initial.state -band $initial.control
try {
    [ReaderEmulatorTimer]::Set($emulatorProcess.Handle, ($initial.control -bor $flag), ($state -band (-bnot $flag)))
    & $Record
} finally {
    if (-not $emulatorProcess.HasExited) {
        [ReaderEmulatorTimer]::Set($emulatorProcess.Handle, $initial.control, $state)
    }
}
