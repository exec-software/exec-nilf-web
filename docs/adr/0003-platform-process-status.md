# ADR 0003 — Preserve native Windows exit status in platform evidence

Status — Accepted

## Context

The Windows web job stopped at `unit-0-compile` with empty output and
exit code 4294967295 on both sides of the checkout change. The runner
uses Python 3.12.10. Its [SystemExit implementation](https://github.com/python/cpython/blob/v3.12.10/Python/pythonrun.c#L700)
converts an integer through a signed C long. On Windows, an unsigned child
status above 2147483647 can therefore become -1 before it reaches the report.

## Decision

Keep the job assignment barrier and process cleanup. Relay each Windows
exit code via its signed 32-bit representation. Record the returned DWORD
in the command report and show both decimal and hexadecimal values when
a command fails. Keep all success criteria and the framework pin unchanged.

## Tradeoffs

The mapping is specific to Windows. POSIX signal statuses keep their
original meaning. Reporting a native status helps identify the cause of
a compiler failure but does not by itself fix one.

## Verification

Run `python3 -B tests/test_platform_status.py`. The portable cases check
the signed boundary and the job barrier. Windows also runs an isolated
child that exits normally with the same bits as 0xC00000FD. The platform
workflow runs the test before building the compiler.

## Windows compiler stack

[Run 52313864073](https://github.com/exec-software/exec-nilf-web/actions/runs/52313864073/job/161791142645)
then reported `0xC00000FD` (stack overflow) while compiling the full Matrix
suite. The test runner, compiler sources and SDK revisions were unchanged.
The MSVC linker [reserves 1 MiB by default](https://learn.microsoft.com/en-us/cpp/build/reference/stack-stack-allocations).
Use an 8 MiB stack reserve for this job's `nilcompiler` only. A CMake
project include defers the link option until the target exists. This
leaves the framework checkout clean and does not change the interpreter
or the test inputs. The larger virtual address reservation does not
commit the entire stack upfront.

The workflow checks the linked compiler's PE32+ `SizeOfStackReserve`
before running all 1,151 HTTP checks and the loopback contracts. A stock
Windows SDK built from the old pin may still hit the smaller stack limit.
Remove the include once the selected framework provides this reservation.
