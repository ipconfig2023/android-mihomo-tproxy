package dev.tproxy.controller;

/** Dependency-free JVM regression tests for controller mode result handling. */
public final class ModeResultTest {
    private static int passed = 0;

    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
        passed++;
    }

    public static void main(String[] args) {
        // Regression for the review finding: a successful stop reports stopped,
        // enabled=false and mihomoRunning=false; it must not require "active".
        check(ModeResult.isApplied("off", "off", false, false, "stopped", false),
                "successful off must be accepted");
        check(ModeResult.isApplied("off", "off", false, false, "stopped", true),
                "off success must not depend on rule state");
        check(!ModeResult.isApplied("off", "off", true, true, "active", true),
                "still-running active proxy is not off");
        check(!ModeResult.isApplied("off", "off", false, false, "error", false),
                "error state is not successful off");
        check(!ModeResult.isApplied("off", "whitelist", false, false, "stopped", false),
                "wrong actual mode is a failure");

        check(ModeResult.isApplied("whitelist", "whitelist", true, true, "active", true),
                "whitelist active is success");
        check(!ModeResult.isApplied("whitelist", "whitelist", true, true, "active", false),
                "whitelist without intact rules is failure");
        check(!ModeResult.isApplied("whitelist", "whitelist", true, false, "active", true),
                "whitelist without mihomo is failure");
        check(!ModeResult.isApplied("whitelist", "whitelist", false, false, "stopped", false),
                "stopped whitelist is failure");

        check(ModeResult.isApplied("global", "global", true, true, "active", true),
                "global active is success");
        check(!ModeResult.isApplied("global", "global", true, true, "error", true),
                "global error is failure");
        check(!ModeResult.isApplied("global", "custom", true, true, "active", true),
                "wrong mode for global is failure");

        check("代理已关闭".equals(ModeResult.successMessage("off")), "off success toast");
        check("分应用代理已开启".equals(ModeResult.successMessage("whitelist")), "whitelist success toast");
        check("全局代理已开启".equals(ModeResult.successMessage("global")), "global success toast");
        System.out.println("ModeResultTest: " + passed + " assertions passed");
    }
}
