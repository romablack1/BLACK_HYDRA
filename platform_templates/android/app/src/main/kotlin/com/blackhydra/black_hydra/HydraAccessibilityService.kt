package com.blackhydra.black_hydra

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.WindowManager

class HydraAccessibilityService : AccessibilityService() {
    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Remote commands are explicit, token-authenticated and limited to
        // gestures/global actions/text. We do not inspect or export UI content.
    }

    override fun onInterrupt() = Unit

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    fun dispatchRemoteGesture(
        action: String,
        normalX: Double,
        normalY: Double,
        normalEndX: Double?,
        normalEndY: Double?,
        durationMs: Int
    ): Boolean {
        if (normalX !in 0.0..1.0 || normalY !in 0.0..1.0) return false
        val displaySize = currentDisplaySize()
        val x = (normalX * (displaySize.first - 1)).toFloat()
        val y = (normalY * (displaySize.second - 1)).toFloat()
        if (action != "tap" && action != "swipe") return false
        val path = Path()
        path.moveTo(x, y)
        if (action == "tap") {
            // GestureDescription expects a stroked path; a one-pixel segment
            // preserves tap semantics while avoiding a zero-length contour.
            val tapX = if (x + 1f < displaySize.first) x + 1f else (x - 1f).coerceAtLeast(0f)
            path.lineTo(tapX, y)
        } else {
            val endX = normalEndX ?: return false
            val endY = normalEndY ?: return false
            if (endX !in 0.0..1.0 || endY !in 0.0..1.0) return false
            path.lineTo(
                (endX * (displaySize.first - 1)).toFloat(),
                (endY * (displaySize.second - 1)).toFloat()
            )
        }
        val duration = durationMs.coerceIn(80, 1500).toLong()
        val stroke = GestureDescription.StrokeDescription(path, 0, duration)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return dispatchGesture(gesture, null, null)
    }

    fun performRemoteGlobalAction(action: String): Boolean {
        val globalAction = when (action) {
            "back" -> GLOBAL_ACTION_BACK
            "home" -> GLOBAL_ACTION_HOME
            "recents" -> GLOBAL_ACTION_RECENTS
            else -> return false
        }
        return performGlobalAction(globalAction)
    }

    fun setFocusedText(text: String): Boolean {
        if (text.length > 1000) return false
        val root = rootInActiveWindow ?: return false
        val target = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: findEditableNode(root)
        if (target == null) {
            root.recycle()
            return false
        }
        val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text) }
        val success = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        if (target !== root) target.recycle()
        root.recycle()
        return success
    }

    private fun findEditableNode(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isEditable && node.isEnabled) return AccessibilityNodeInfo.obtain(node)
        for (index in 0 until node.childCount) {
            val child = node.getChild(index) ?: continue
            val found = findEditableNode(child)
            child.recycle()
            if (found != null) return found
        }
        return null
    }

    private fun currentDisplaySize(): Pair<Int, Int> {
        val windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        val metrics = android.util.DisplayMetrics()
        @Suppress("DEPRECATION")
        windowManager.defaultDisplay.getRealMetrics(metrics)
        return Pair(metrics.widthPixels.coerceAtLeast(1), metrics.heightPixels.coerceAtLeast(1))
    }

    companion object {
        @Volatile
        var instance: HydraAccessibilityService? = null
            private set
    }
}
