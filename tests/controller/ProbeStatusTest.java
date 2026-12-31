package dev.tproxy.controller;

public final class ProbeStatusTest {
    private static int assertions;

    private static void eq(Object actual, Object expected, String label) {
        assertions++;
        if (!expected.equals(actual)) throw new AssertionError(label + ": " + actual + " != " + expected);
    }

    public static void main(String[] args) {
        eq(ProbeStatus.TIMEOUT_MS, 5000, "timeout budget");
        // Successful records are strictly inside the timeout budget.
        eq(ProbeStatus.state(1, true, true), ProbeStatus.State.AVAILABLE, "1ms");
        eq(ProbeStatus.state(4999, true, true), ProbeStatus.State.AVAILABLE, "4999ms boundary");
        eq(ProbeStatus.state(5000, true, true), ProbeStatus.State.FAILED, "5000ms stale record at boundary");
        eq(ProbeStatus.state(5001, true, true), ProbeStatus.State.FAILED, "5001ms stale record");
        // Mihomo writes delay=0 for both failure and timeout; they share one label.
        eq(ProbeStatus.state(0, true, true), ProbeStatus.State.FAILED, "failed probe with history");
        eq(ProbeStatus.label(0, true, true), "测速失败/超时", "failed/timeout label");
        eq(ProbeStatus.state(0, true, false), ProbeStatus.State.PENDING, "never probed");
        eq(ProbeStatus.label(0, true, false), "待测速", "pending label");
        eq(ProbeStatus.state(-1, true, false), ProbeStatus.State.PENDING, "missing history");
        eq(ProbeStatus.state(0, false, false), ProbeStatus.State.UNAVAILABLE, "current unavailable");
        eq(ProbeStatus.state(73, false, true), ProbeStatus.State.UNAVAILABLE, "old positive delay with alive false");
        eq(ProbeStatus.state(0, false, true), ProbeStatus.State.UNAVAILABLE, "failed and alive false");
        eq(ProbeStatus.label(73, false, true), "不可用", "unavailable label");
        for (int delay : new int[]{-1, 0, 1, 73, 4999, 5000, 5001, 9000}) {
            eq(ProbeStatus.selectable(delay, true, false), ProbeStatus.state(delay, true, false) == ProbeStatus.State.AVAILABLE, "guard sync " + delay);
        }
        eq(ProbeStatus.selectable(73, true, true), true, "select healthy");
        eq(ProbeStatus.selectable(0, true, true), false, "block failed");
        eq(ProbeStatus.selectable(5000, true, true), false, "block boundary");
        eq(ProbeStatus.selectable(73, false, true), false, "block alive false");
        System.out.println("ProbeStatusTest: " + assertions + " assertions passed");
    }
}
