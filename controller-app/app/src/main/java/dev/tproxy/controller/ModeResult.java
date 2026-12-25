package dev.tproxy.controller;

/** Pure mode-result logic shared by the UI and JVM regression tests. */
public final class ModeResult {
    private ModeResult() { }

    /**
     * Returns true only when the requested mode reached its expected settled
     * state. Turning the proxy off is successful when it is actually stopped,
     * not when runtimeState is "active".
     */
    public static boolean isApplied(String requestedMode, String actualMode,
                                    boolean enabled, boolean mihomoRunning,
                                    String runtimeState, boolean rulesIntact) {
        if (requestedMode == null || !requestedMode.equals(actualMode)) return false;
        if ("off".equals(requestedMode)) {
            return !enabled && !mihomoRunning && "stopped".equals(runtimeState);
        }
        if ("whitelist".equals(requestedMode) || "global".equals(requestedMode)) {
            return enabled && mihomoRunning && "active".equals(runtimeState) && rulesIntact;
        }
        return false;
    }

    public static String successMessage(String mode) {
        if ("off".equals(mode)) return "代理已关闭";
        if ("whitelist".equals(mode)) return "分应用代理已开启";
        if ("global".equals(mode)) return "全局代理已开启";
        return "模式已切换";
    }
}
