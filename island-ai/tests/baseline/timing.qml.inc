    // Read only from the guest's swap callback and final tab check.
    function probeContent(tab) {
        if (!isExpanded) return false
        if (!visible || resolvedTab !== tab || contentWrapper.opacity < 0.95 ||
                contentWrapper.scale < 0.99 || islandBody.width < clampedExpandedWidth * 0.98 ||
                islandBody.height < targetExpandedHeight * 0.98) return false
        const view = @VIEW@
        if (view !== contentWrapper && typeof trialReady !== "undefined" && !trialReady) return false
        return Boolean(view && view.visible && view.enabled && view.width > 0 && view.height > 0)
    }
