package dev.tproxy.controller;

/**
 * Pure probe-status policy shared by the home card, node list, sorting and
 * selection guard. The 5000ms value must match runtime.awk timeout:5000.
 *
 * Mihomo records both connection failures and timed-out probes as delay=0;
 * the API does not distinguish them. FAILED therefore intentionally covers
 * both cases and is labeled "测速失败/超时".
 */
final class ProbeStatus {
    static final int TIMEOUT_MS = 5000;

    enum State { AVAILABLE, FAILED, PENDING, UNAVAILABLE }

    private ProbeStatus() { }

    static boolean validDelay(int delay) {
        return delay > 0 && delay < TIMEOUT_MS;
    }

    static State state(int delay, boolean alive, boolean hasHistory) {
        if (!alive) return State.UNAVAILABLE;
        if (validDelay(delay)) return State.AVAILABLE;
        if (hasHistory || delay >= TIMEOUT_MS) return State.FAILED;
        return State.PENDING;
    }

    static boolean selectable(int delay, boolean alive, boolean hasHistory) {
        return state(delay, alive, hasHistory) == State.AVAILABLE;
    }

    static String label(int delay, boolean alive, boolean hasHistory) {
        State state = state(delay, alive, hasHistory);
        if (state == State.AVAILABLE) return delay + " ms";
        if (state == State.FAILED) return "测速失败/超时";
        if (state == State.PENDING) return "待测速";
        return "不可用";
    }
}
