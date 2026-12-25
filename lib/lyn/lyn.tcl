# lib/lyn/lyn.tcl — Master Lyn-Tcl Framework Loader

set _lyn_dir [file dirname [info script]]
foreach _mod {
    core.tcl
    json.tcl
    crypto.tcl
    env.tcl
    sources.tcl
    http.tcl
    body.tcl
    visitor.tcl
    mask.tcl
    redact.tcl
    sqlvalues.tcl
    middleware.tcl
    db.tcl
    sqlguard.tcl
    auth.tcl
    permissions.tcl
    validation.tcl
    filelock.tcl
    activity.tcl
    batteries.tcl
    runtime.tcl
    js.tcl
    jsx.tcl
    flow.tcl
    places.tcl
    ssr.tcl
    compiler.tcl
    sent.tcl
    routing.tcl
    rpc.tcl
    project.tcl
    graph.tcl
    dev.tcl
    portinfo.tcl
    uikit.tcl
    registry.tcl
    scaffold.tcl
    demo.tcl
    taskruns.tcl
    studio.tcl
    admin.tcl
    server.tcl
    app.tcl
    testing.tcl
    cli.tcl
} {
    source [file join $_lyn_dir $_mod]
}

unset _lyn_dir _mod
