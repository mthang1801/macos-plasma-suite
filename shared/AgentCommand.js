.pragma library

function quote(arg) {
    return "'" + String(arg === undefined || arg === null ? "" : arg).replace(/'/g, "'\\''") + "'";
}

// The agent's program with its arguments, or the Python helper with its own. The helper also runs when the
// program is gone, and when it ends with 2: then it does not know what it is asked, and has done nothing.
// The arguments are already quoted.
function build(program, programArgs, helper, helperArgs) {
    const python = "exec python3 -B " + quote(helper) + " " + helperArgs;
    if (!program) {
        return python;
    }
    const file = quote(program);
    return "if [ -x " + file + " ]; then " + file + " " + programArgs + "; s=$?; [ $s -eq 2 ] || exit $s; fi; "
        + python;
}
