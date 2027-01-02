#+build windows
package pty_windows

// Minimal Win32 kernel32 bindings not present in Odin dev-2026-10
// core:sys/windows: ConPTY (consoleapi.h), ProcThreadAttribute (processthreadsapi.h),
// and Job Objects (jobapi2.h / winnt.h).

import "core:sync"
import windows "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

HPCON :: distinct rawptr
PROC_THREAD_ATTRIBUTE_LIST :: distinct rawptr

// winbase.h: ProcThreadAttributeValue(22, FALSE, TRUE, FALSE)
PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE :: windows.ULONG_PTR(0x0002_0016)

// minwinbase.h: STATUS_PENDING
STILL_ACTIVE :: windows.DWORD(259)

// winnt.h: Job Object constants and structures.
JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE          :: windows.DWORD(0x0000_2000)
JobObjectBasicAccountingInformation         :: windows.DWORD(1)
JobObjectAssociateCompletionPortInformation :: windows.DWORD(7)
JobObjectExtendedLimitInformation           :: windows.DWORD(9)
JOB_OBJECT_MSG_ACTIVE_PROCESS_ZERO          :: windows.DWORD(4)

STARTUPINFOEXW :: struct {
	StartupInfo:     windows.STARTUPINFOW,
	lpAttributeList: PROC_THREAD_ATTRIBUTE_LIST,
}

JOBOBJECT_BASIC_LIMIT_INFORMATION :: struct {
	PerProcessUserTimeLimit: windows.LARGE_INTEGER,
	PerJobUserTimeLimit:     windows.LARGE_INTEGER,
	LimitFlags:              windows.DWORD,
	MinimumWorkingSetSize:   windows.SIZE_T,
	MaximumWorkingSetSize:   windows.SIZE_T,
	ActiveProcessLimit:      windows.DWORD,
	Affinity:                windows.ULONG_PTR,
	PriorityClass:           windows.DWORD,
	SchedulingClass:         windows.DWORD,
}

IO_COUNTERS :: struct {
	ReadOperationCount:  u64,
	WriteOperationCount: u64,
	OtherOperationCount: u64,
	ReadTransferCount:   u64,
	WriteTransferCount:  u64,
	OtherTransferCount:  u64,
}

JOBOBJECT_EXTENDED_LIMIT_INFORMATION :: struct {
	BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION,
	IoInfo:                IO_COUNTERS,
	ProcessMemoryLimit:    windows.SIZE_T,
	JobMemoryLimit:        windows.SIZE_T,
	PeakProcessMemoryUsed: windows.SIZE_T,
	PeakJobMemoryUsed:     windows.SIZE_T,
}

JOBOBJECT_BASIC_ACCOUNTING_INFORMATION :: struct {
	TotalUserTime:            windows.LARGE_INTEGER,
	TotalKernelTime:          windows.LARGE_INTEGER,
	ThisPeriodTotalUserTime:  windows.LARGE_INTEGER,
	ThisPeriodTotalKernelTime: windows.LARGE_INTEGER,
	TotalPageFaultCount:      windows.DWORD,
	TotalProcesses:           windows.DWORD,
	ActiveProcesses:          windows.DWORD,
	TotalTerminatedProcesses: windows.DWORD,
}

JOBOBJECT_ASSOCIATE_COMPLETION_PORT :: struct {
	CompletionKey:  windows.PVOID,
	CompletionPort: windows.HANDLE,
}

Release_Pseudo_Console_Proc :: #type proc "system" (hPC: HPCON) -> windows.HRESULT

@(default_calling_convention = "system")
foreign kernel32 {
	CreatePseudoConsole :: proc(
		size: windows.COORD,
		hInput: windows.HANDLE,
		hOutput: windows.HANDLE,
		dwFlags: windows.DWORD,
		phPC: ^HPCON,
	) -> windows.HRESULT ---

	ResizePseudoConsole :: proc(hPC: HPCON, size: windows.COORD) -> windows.HRESULT ---

	ClosePseudoConsole :: proc(hPC: HPCON) ---

	InitializeProcThreadAttributeList :: proc(
		lpAttributeList: PROC_THREAD_ATTRIBUTE_LIST,
		dwAttributeCount: windows.DWORD,
		dwFlags: windows.DWORD,
		lpSize: ^windows.SIZE_T,
	) -> windows.BOOL ---

	UpdateProcThreadAttribute :: proc(
		lpAttributeList: PROC_THREAD_ATTRIBUTE_LIST,
		dwFlags: windows.DWORD,
		Attribute: windows.ULONG_PTR,
		lpValue: windows.PVOID,
		cbSize: windows.SIZE_T,
		lpPreviousValue: windows.PVOID,
		lpReturnSize: ^windows.SIZE_T,
	) -> windows.BOOL ---

	DeleteProcThreadAttributeList :: proc(lpAttributeList: PROC_THREAD_ATTRIBUTE_LIST) ---

	CreateJobObjectW :: proc(
		lpJobAttributes: windows.LPSECURITY_ATTRIBUTES,
		lpName: windows.LPCWSTR,
	) -> windows.HANDLE ---

	SetInformationJobObject :: proc(
		hJob: windows.HANDLE,
		JobObjectInformationClass: windows.DWORD,
		lpJobObjectInformation: windows.LPVOID,
		cbJobObjectInformationLength: windows.DWORD,
	) -> windows.BOOL ---

	QueryInformationJobObject :: proc(
		hJob: windows.HANDLE,
		JobObjectInformationClass: windows.DWORD,
		lpJobObjectInformation: windows.LPVOID,
		cbJobObjectInformationLength: windows.DWORD,
		lpReturnLength: windows.LPDWORD,
	) -> windows.BOOL ---

	AssignProcessToJobObject :: proc(hJob: windows.HANDLE, hProcess: windows.HANDLE) -> windows.BOOL ---

	TerminateJobObject :: proc(hJob: windows.HANDLE, uExitCode: windows.UINT) -> windows.BOOL ---
}

@(private = "file")
_release_pc_cached: uintptr // 0 = unchecked, 1 = unavailable, else proc ptr

// _release_pseudo_console resolves ReleasePseudoConsole at runtime from
// kernel32.dll (available on Windows 11 24H2 / Server 2025 build 26100+).
@(private = "package")
_release_pseudo_console :: proc() -> Release_Pseudo_Console_Proc {
	v := sync.atomic_load(&_release_pc_cached)
	if v == 1 do return nil
	if v != 0 do return Release_Pseudo_Console_Proc(rawptr(v))

	k32_name := [?]u16{'k', 'e', 'r', 'n', 'e', 'l', '3', '2', '.', 'd', 'l', 'l', 0}
	mod := windows.GetModuleHandleW(cstring16(&k32_name[0]))
	fn: rawptr
	if mod != nil {
		fn = windows.GetProcAddress(mod, "ReleasePseudoConsole")
	}
	if fn == nil {
		sync.atomic_store(&_release_pc_cached, 1)
		return nil
	}
	sync.atomic_store(&_release_pc_cached, uintptr(fn))
	return Release_Pseudo_Console_Proc(fn)
}
