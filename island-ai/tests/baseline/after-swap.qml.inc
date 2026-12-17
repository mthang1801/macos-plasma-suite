    // Experimental gate. Keep loaders inactive until this opening's first swap.
    // Missing frame notifications must fail the guest trial.
    property bool probePainted: false
    onVisibleChanged: probePainted = false
    onFrameSwapped: {
        if (visible && !probePainted) probePainted = true
    }
