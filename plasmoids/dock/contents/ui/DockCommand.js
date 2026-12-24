.pragma library

function quote(arg) {
    return "'" + String(arg || "").replace(/'/g, "'\\''") + "'";
}

// The agent's program with its arguments, or the Python helper with its own: always one of the two, also
// when the program was deleted while the agent runs. The arguments are already quoted.
function build(program, programArgs, helper, helperArgs) {
    const python = "python3 -B " + quote(helper) + " " + helperArgs;
    if (!program) {
        return python;
    }
    const file = quote(program);
    return "if [ -x " + file + " ]; then exec " + file + " " + programArgs + "; else exec " + python + "; fi";
}
