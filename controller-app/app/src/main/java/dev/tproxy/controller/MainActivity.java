package dev.tproxy.controller;

import android.app.Activity;
import android.app.Dialog;
import android.animation.ValueAnimator;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.InputType;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.inputmethod.EditorInfo;
import android.view.animation.AccelerateDecelerateInterpolator;
import android.widget.BaseAdapter;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.CompoundButton;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.text.Collator;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

/**
 * Local-only controller for the TProxy Meta Magisk module.
 *
 * The app never reads or stores the mihomo API secret. Every privileged action
 * is delegated to ctl.sh, whose outputs are already redacted and never include
 * credentials. Root is obtained through Magisk/KernelSU's normal su prompt.
 */
public class MainActivity extends Activity {
    private static final String CTL = "sh /data/adb/modules/tproxy_meta/ctl.sh ";

    // White + royal-blue palette.
    private static final int BG = Color.parseColor("#FFFFFF");
    private static final int CARD = Color.parseColor("#FFFFFF");
    private static final int CARD_DARK = Color.parseColor("#FFFFFF");
    private static final int CARD_STROKE = Color.parseColor("#D6E0EE");
    private static final int INPUT = Color.parseColor("#FFFFFF");
    private static final int TEXT = Color.parseColor("#12213A");
    private static final int MUTED = Color.parseColor("#64748B");
    private static final int ACCENT = Color.parseColor("#1D4ED8");
    private static final int ACCENT_DARK = Color.parseColor("#FFFFFF");
    private static final int ACCENT_BG = Color.parseColor("#E3EDFF");
    private static final int WARN = Color.parseColor("#B45309");
    private static final int DANGER = Color.parseColor("#DC2626");
    private static final int ROW_SELECTED = Color.parseColor("#E8F1FF");
    private static final int AI_BG = Color.parseColor("#EFF5FF");
    private static final int WARN_BG = Color.parseColor("#FFF7E6");
    private static final int DANGER_BG = Color.parseColor("#FEECEC");
    private static final int BREATH_GREEN = Color.parseColor("#22C55E");
    private static final long NODE_REFRESH_MS = 60000L;

    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());

    private final List<AppItem> allApps = new ArrayList<>();
    private final Set<String> baselineWhitelist = new HashSet<>();
    private final ModeCard[] modeCards = new ModeCard[3];

    private LinearLayout statusPill;
    private TextView statusPillText;
    private View statusDot;
    private ValueAnimator statusBreath;
    private TextView statusDetail;
    private TextView errorLine;
    private TextView selectedCountView;
    private TextView dirtyView;
    private TextView saveButton;
    private TextView selectVisibleButton;
    private TextView clearVisibleButton;
    private ProgressBar progress;
    private EditText searchInput;
    private CheckBox onlySelectedBox;
    private ListView listView;
    private TextView emptyView;
    private AppAdapter adapter;
    private LinearLayout nodeCard;
    private TextView nodeLabelView;
    private TextView nodeRegionView;
    private TextView nodeNameView;
    private TextView nodeDelayView;
    private TextView nodeMetaView;
    private TextView nodeAiView;
    private TextView nodeAllLink;
    private LinearLayout airportsEntry;
    private TextView airportsEntrySub;
    private NodeSnapshot nodeSnapshot;
    private final List<AirportInfo> airportList = new ArrayList<>();
    private final Map<String, AirportCheck> airportChecks = new HashMap<>();
    private boolean airportsLoaded = false;
    private boolean airportBusy = false;
    private boolean nodeSelecting = false;
    private boolean destroyed = false;

    private boolean busy = true;
    private boolean dirty = false;
    private boolean appsLoaded = false;
    private String currentMode = "off";
    private String runtimeState = "stopped";
    private boolean enabled = false;
    private boolean mihomoRunning = false;
    private boolean rulesIntact = false;
    private int reportedWhitelistCount = 0;
    private String lastError = "";
    private final Runnable nodeTicker = new Runnable() {
        @Override public void run() {
            if (destroyed || isFinishing() || isDestroyed()) return;
            if (!busy) refreshNodes(false);
            main.postDelayed(this, NODE_REFRESH_MS);
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().setStatusBarColor(BG);
        getWindow().setNavigationBarColor(BG);
        setContentView(buildUi());
        loadEverything();
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (enabled && mihomoRunning && "active".equals(runtimeState)) startStatusBreath();
        main.removeCallbacks(nodeTicker);
        main.postDelayed(nodeTicker, NODE_REFRESH_MS);
    }

    @Override
    protected void onPause() {
        stopStatusBreath();
        main.removeCallbacks(nodeTicker);
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        destroyed = true;
        stopStatusBreath();
        main.removeCallbacksAndMessages(null);
        super.onDestroy();
        executor.shutdownNow();
    }

    // ---------------------------------------------------------------------
    // UI construction
    // ---------------------------------------------------------------------

    private int dp(float v) {
        return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()));
    }

    private GradientDrawable rounded(int fill, float radiusDp, int strokeColor, int strokeDp) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(fill);
        g.setCornerRadius(dp(radiusDp));
        if (strokeDp > 0) g.setStroke(dp(strokeDp), strokeColor);
        return g;
    }

    private TextView textView(String text, float sp, int color, boolean bold) {
        TextView v = new TextView(this);
        v.setText(text);
        v.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        v.setTextColor(color);
        if (bold) v.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
        v.setIncludeFontPadding(false);
        return v;
    }

    private View buildUi() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);
        root.setPadding(dp(16), dp(36), dp(16), dp(10));

        // Header -----------------------------------------------------------
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.TOP);

        LinearLayout titles = new LinearLayout(this);
        titles.setOrientation(LinearLayout.VERTICAL);
        titles.setGravity(Gravity.TOP);
        titles.setPadding(0, dp(16), 0, 0);
        TextView title = textView("TProxy 控制台", 14, DANGER, true);
        title.setGravity(Gravity.START);
        titles.addView(title);
        header.addView(titles, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        statusPill = new LinearLayout(this);
        statusPill.setOrientation(LinearLayout.HORIZONTAL);
        statusPill.setGravity(Gravity.CENTER);
        statusPill.setPadding(dp(11), dp(6), dp(12), dp(6));
        statusPill.setBackground(rounded(CARD, 20, CARD, 0));
        statusPill.setOnClickListener(v -> refreshStatus());
        statusDot = new View(this);
        GradientDrawable initialDot = new GradientDrawable();
        initialDot.setShape(GradientDrawable.OVAL);
        initialDot.setColor(Color.parseColor("#94A3B8"));
        statusDot.setBackground(initialDot);
        LinearLayout.LayoutParams dotLp = new LinearLayout.LayoutParams(dp(8), dp(8));
        dotLp.setMargins(0, 0, dp(6), 0);
        statusPill.addView(statusDot, dotLp);
        statusPillText = textView("读取中…", 12, MUTED, true);
        statusPillText.setSingleLine(true);
        statusPill.addView(statusPillText);
        header.addView(statusPill);
        root.addView(header);

        // Mode cards -------------------------------------------------------
        LinearLayout modeRow = new LinearLayout(this);
        modeRow.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams modeRowLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        modeRowLp.topMargin = dp(18);
        root.addView(modeRow, modeRowLp);

        modeCards[0] = makeModeCard("off", "关闭代理");
        modeCards[1] = makeModeCard("whitelist", "分应用代理");
        modeCards[2] = makeModeCard("global", "全局代理");
        for (ModeCard card : modeCards) {
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
            lp.setMargins(dp(3), 0, dp(3), 0);
            card.view.setOnClickListener(v -> onModeClicked(card.mode));
            modeRow.addView(card.view, lp);
        }

        statusDetail = textView("正在读取模块状态…", 13, Color.parseColor("#475569"), false);
        LinearLayout.LayoutParams detailLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        detailLp.topMargin = dp(12);
        root.addView(statusDetail, detailLp);

        errorLine = textView("", 12, DANGER, false);
        errorLine.setVisibility(View.GONE);
        LinearLayout.LayoutParams errLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        errLp.topMargin = dp(6);
        root.addView(errorLine, errLp);

        progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        progress.setIndeterminate(true);
        progress.setProgressTintList(android.content.res.ColorStateList.valueOf(ACCENT));
        progress.setVisibility(View.GONE);
        LinearLayout.LayoutParams progLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(4));
        progLp.topMargin = dp(8);
        root.addView(progress, progLp);

        // Current node / all-nodes entry -----------------------------------
        LinearLayout.LayoutParams nodeCardLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        nodeCardLp.topMargin = dp(12);
        root.addView(buildNodeCard(), nodeCardLp);

        LinearLayout.LayoutParams airportsLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        airportsLp.topMargin = dp(9);
        root.addView(buildAirportsEntry(), airportsLp);

        // Whitelist header -------------------------------------------------
        LinearLayout wlHeader = new LinearLayout(this);
        wlHeader.setOrientation(LinearLayout.HORIZONTAL);
        wlHeader.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams wlHeaderLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        wlHeaderLp.topMargin = dp(14);
        root.addView(wlHeader, wlHeaderLp);

        TextView wlTitle = textView("应用代理白名单", 18, TEXT, true);
        wlHeader.addView(wlTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        selectedCountView = textView("已选 0", 12, ACCENT, true);
        selectedCountView.setGravity(Gravity.CENTER);
        selectedCountView.setPadding(dp(10), dp(5), dp(10), dp(5));
        selectedCountView.setBackground(rounded(ACCENT_BG, 14, ACCENT_BG, 0));
        wlHeader.addView(selectedCountView);

        // Search row -------------------------------------------------------
        LinearLayout searchRow = new LinearLayout(this);
        searchRow.setOrientation(LinearLayout.HORIZONTAL);
        searchRow.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams searchRowLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        searchRowLp.topMargin = dp(10);
        root.addView(searchRow, searchRowLp);

        searchInput = new EditText(this);
        searchInput.setHint("搜索应用名或包名");
        searchInput.setHintTextColor(MUTED);
        searchInput.setTextColor(TEXT);
        searchInput.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        searchInput.setSingleLine(true);
        searchInput.setImeOptions(EditorInfo.IME_ACTION_SEARCH);
        searchInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD);
        searchInput.setBackground(rounded(INPUT, 12, CARD_STROKE, 1));
        searchInput.setPadding(dp(12), dp(10), dp(12), dp(10));
        searchRow.addView(searchInput, new LinearLayout.LayoutParams(0, dp(44), 1f));

        onlySelectedBox = new CheckBox(this);
        onlySelectedBox.setText("仅看已选");
        onlySelectedBox.setTextColor(MUTED);
        onlySelectedBox.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        onlySelectedBox.setButtonTintList(android.content.res.ColorStateList.valueOf(ACCENT));
        onlySelectedBox.setPadding(dp(8), 0, 0, 0);
        searchRow.addView(onlySelectedBox);

        // App list ---------------------------------------------------------
        FrameLayout listWrap = new FrameLayout(this);
        listWrap.setBackground(rounded(CARD_DARK, 14, CARD_STROKE, 1));
        LinearLayout.LayoutParams listWrapLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f);
        listWrapLp.topMargin = dp(10);
        root.addView(listWrap, listWrapLp);

        listView = new ListView(this);
        listView.setDivider(null);
        listView.setDividerHeight(0);
        listView.setVerticalScrollBarEnabled(false);
        listView.setFastScrollEnabled(true);
        listView.setSelector(new android.graphics.drawable.ColorDrawable(Color.TRANSPARENT));
        listView.setPadding(0, dp(4), 0, dp(4));
        listView.setClipToPadding(false);
        adapter = new AppAdapter();
        listView.setAdapter(adapter);
        listWrap.addView(listView, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        emptyView = textView("正在加载应用列表…", 13, MUTED, false);
        emptyView.setGravity(Gravity.CENTER);
        listWrap.addView(emptyView, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        // Bottom action bar ------------------------------------------------
        LinearLayout bottom = new LinearLayout(this);
        bottom.setOrientation(LinearLayout.HORIZONTAL);
        bottom.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams bottomLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        bottomLp.topMargin = dp(10);
        root.addView(bottom, bottomLp);

        dirtyView = textView("读取白名单…", 11, MUTED, false);
        bottom.addView(dirtyView, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        selectVisibleButton = makeSmallButton("全选可见", CARD, Color.parseColor("#334155"));
        clearVisibleButton = makeSmallButton("清空可见", CARD, Color.parseColor("#334155"));
        saveButton = makeSmallButton("保存并应用", ACCENT, ACCENT_DARK);
        saveButton.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
        LinearLayout.LayoutParams smallLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36));
        smallLp.setMargins(dp(4), 0, 0, 0);
        bottom.addView(selectVisibleButton, smallLp);
        LinearLayout.LayoutParams smallLp2 = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36));
        smallLp2.setMargins(dp(4), 0, 0, 0);
        bottom.addView(clearVisibleButton, smallLp2);
        LinearLayout.LayoutParams saveLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36));
        saveLp.setMargins(dp(8), 0, 0, 0);
        bottom.addView(saveButton, saveLp);

        selectVisibleButton.setOnClickListener(v -> setVisibleChecked(true));
        clearVisibleButton.setOnClickListener(v -> setVisibleChecked(false));
        saveButton.setOnClickListener(v -> saveWhitelist());

        searchInput.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) { }
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) { }
            @Override public void afterTextChanged(Editable s) { refreshFilter(); }
        });
        onlySelectedBox.setOnCheckedChangeListener((buttonView, isChecked) -> refreshFilter());

        updateModeCards();
        updateBottomBar();
        return root;
    }

    private View buildNodeCard() {
        nodeCard = new LinearLayout(this);
        nodeCard.setOrientation(LinearLayout.VERTICAL);
        nodeCard.setPadding(dp(14), dp(12), dp(14), dp(11));
        nodeCard.setBackground(rounded(CARD, 14, CARD_STROKE, 1));
        nodeCard.setClickable(true);
        nodeCard.setFocusable(true);
        nodeCard.setOnClickListener(v -> {
            if (nodeSnapshot != null) {
                showAllNodesDialog();
            } else {
                Toast.makeText(this, "正在读取节点信息…", Toast.LENGTH_SHORT).show();
                refreshNodes(false);
            }
        });

        LinearLayout top = new LinearLayout(this);
        top.setOrientation(LinearLayout.HORIZONTAL);
        top.setGravity(Gravity.CENTER_VERTICAL);
        nodeLabelView = textView("当前节点", 12, MUTED, false);
        top.addView(nodeLabelView, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        nodeAllLink = textView("全部节点 ›", 12, ACCENT, true);
        top.addView(nodeAllLink);
        nodeCard.addView(top);

        LinearLayout mainRow = new LinearLayout(this);
        mainRow.setOrientation(LinearLayout.HORIZONTAL);
        mainRow.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams mainRowLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        mainRowLp.topMargin = dp(7);
        nodeCard.addView(mainRow, mainRowLp);

        LinearLayout nodeText = new LinearLayout(this);
        nodeText.setOrientation(LinearLayout.VERTICAL);
        nodeRegionView = textView("读取节点信息…", 17, TEXT, true);
        nodeNameView = textView("", 12, Color.parseColor("#475569"), false);
        nodeNameView.setSingleLine(true);
        nodeNameView.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams nameLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        nameLp.topMargin = dp(3);
        nodeText.addView(nodeRegionView);
        nodeText.addView(nodeNameView, nameLp);
        mainRow.addView(nodeText, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        nodeDelayView = textView("-- ms", 13, MUTED, true);
        nodeDelayView.setGravity(Gravity.CENTER);
        nodeDelayView.setPadding(dp(11), dp(6), dp(11), dp(6));
        nodeDelayView.setBackground(rounded(CARD_DARK, 10, CARD_STROKE, 1));
        LinearLayout.LayoutParams delayLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        delayLp.setMargins(dp(10), 0, 0, 0);
        mainRow.addView(nodeDelayView, delayLp);

        nodeMetaView = textView("协议 -- · 尚未测速", 11, MUTED, false);
        LinearLayout.LayoutParams metaLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        metaLp.topMargin = dp(7);
        nodeCard.addView(nodeMetaView, metaLp);

        nodeAiView = textView("AI 线路：读取中…", 11, MUTED, false);
        nodeAiView.setSingleLine(true);
        nodeAiView.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams aiLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        aiLp.topMargin = dp(5);
        nodeCard.addView(nodeAiView, aiLp);
        return nodeCard;
    }

    private View buildAirportsEntry() {
        airportsEntry = new LinearLayout(this);
        airportsEntry.setOrientation(LinearLayout.HORIZONTAL);
        airportsEntry.setGravity(Gravity.CENTER_VERTICAL);
        airportsEntry.setPadding(dp(14), dp(10), dp(14), dp(10));
        airportsEntry.setBackground(rounded(CARD, 12, CARD_STROKE, 1));
        airportsEntry.setClickable(true);
        airportsEntry.setFocusable(true);
        airportsEntry.setOnClickListener(v -> showAirportsDialog());

        TextView icon = textView("☁", 20, ACCENT, true);
        icon.setGravity(Gravity.CENTER);
        airportsEntry.addView(icon, new LinearLayout.LayoutParams(dp(30), dp(30)));
        LinearLayout texts = new LinearLayout(this);
        texts.setOrientation(LinearLayout.VERTICAL);
        TextView title = textView("机场订阅管理", 14, TEXT, true);
        airportsEntrySub = textView("更新订阅 · 检测可用性 · 添加/删除", 10.5f, MUTED, false);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        subLp.topMargin = dp(2);
        texts.addView(title);
        texts.addView(airportsEntrySub, subLp);
        LinearLayout.LayoutParams textLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        textLp.setMargins(dp(4), 0, dp(6), 0);
        airportsEntry.addView(texts, textLp);
        TextView arrow = textView("管理 ›", 12, ACCENT, true);
        airportsEntry.addView(arrow);
        return airportsEntry;
    }

    private ModeCard makeModeCard(String mode, String title) {
        ModeCard card = new ModeCard();
        card.mode = mode;
        card.view = new LinearLayout(this);
        card.view.setOrientation(LinearLayout.VERTICAL);
        card.view.setGravity(Gravity.CENTER);
        card.view.setPadding(dp(4), dp(12), dp(4), dp(11));
        card.view.setClickable(true);
        card.view.setFocusable(true);
        card.title = textView(title, 14, TEXT, true);
        card.title.setGravity(Gravity.CENTER);
        card.view.addView(card.title, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return card;
    }

    private TextView makeSmallButton(String text, int bg, int fg) {
        TextView b = textView(text, 12, fg, false);
        b.setGravity(Gravity.CENTER);
        b.setPadding(dp(11), 0, dp(11), 0);
        b.setBackground(rounded(bg, 10, bg == CARD ? CARD_STROKE : bg, bg == CARD ? 1 : 0));
        b.setClickable(true);
        b.setFocusable(true);
        return b;
    }

    // ---------------------------------------------------------------------
    // Status / mode state
    // ---------------------------------------------------------------------

    private void loadEverything() {
        setBusy(true);
        executor.execute(() -> {
            RootResult statusResult = runRoot(CTL + "ui-status", null);
            JSONObject status = extractJson(statusResult.output);
            RootResult nodesResult = runRoot(CTL + "ui-nodes", null);
            NodeSnapshot snapshot = parseNodeSnapshot(nodesResult.output);
            RootResult airportsResult = runRoot(CTL + "airports-list", null);
            List<AirportInfo> loadedAirports = parseAirportList(airportsResult.output);
            RootResult wlResult = runRoot(CTL + "get-packages whitelist", null);
            Set<String> whitelist = new HashSet<>();
            for (String line : wlResult.output.split("\\r?\\n")) {
                String s = line.trim();
                if (s.isEmpty() || s.startsWith("#")) continue;
                whitelist.add(s);
            }
            List<AppItem> loaded = loadInstalledApps(whitelist);
            main.post(() -> {
                baselineWhitelist.clear();
                // Compare only installed packages shown in the editor. The
                // on-disk whitelist may retain entries for temporarily
                // uninstalled apps; they must not make a freshly loaded UI
                // look like it has unsaved edits.
                for (AppItem loadedItem : loaded) {
                    if (whitelist.contains(loadedItem.packageName)) baselineWhitelist.add(loadedItem.packageName);
                }
                allApps.clear();
                allApps.addAll(loaded);
                appsLoaded = true;
                dirty = false;
                if (status != null) {
                    applyStatus(status);
                } else {
                    runtimeState = "error";
                    lastError = statusResult.output.trim();
                    showConnectionError(statusResult.output);
                }
                airportList.clear();
                airportList.addAll(loadedAirports);
                airportsLoaded = true;
                nodeSnapshot = snapshot;
                renderAirportsEntry();
                renderNodeCard();
                setBusy(false);
                refreshFilter();
                updateBottomBar();
            });
        });
    }

    private void refreshStatus() {
        if (busy) return;
        setBusy(true);
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "ui-status", null);
            JSONObject j = extractJson(r.output);
            RootResult nodesResult = runRoot(CTL + "ui-nodes", null);
            NodeSnapshot snapshot = parseNodeSnapshot(nodesResult.output);
            main.post(() -> {
                if (j != null) applyStatus(j);
                else showConnectionError(r.output);
                if (snapshot != null) nodeSnapshot = snapshot;
                renderAirportsEntry();
                renderNodeCard();
                setBusy(false);
            });
        });
    }

    private void refreshNodes(boolean openAfter) {
        if (destroyed || busy) return;
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "ui-nodes", null);
            NodeSnapshot snapshot = parseNodeSnapshot(r.output);
            main.post(() -> {
                if (destroyed) return;
                if (snapshot != null) {
                    nodeSnapshot = snapshot;
                    renderAirportsEntry();
                    renderNodeCard();
                    if (openAfter) showAllNodesDialog();
                } else if (nodeSnapshot == null) {
                    renderNodeCard();
                }
            });
        });
    }

    private static String strategyLabel(RouteInfo main) {
        String selected = main == null || main.selected == null ? "" : main.selected;
        if ("♻️ 稳定回退".equals(selected)) return "♻️ 稳定回退（按顺序故障回退）";
        if ("♻️ 自动选择".equals(selected)) return "♻️ 稳定回退（按顺序故障回退）";
        if ("⚡ 低延迟自动".equals(selected)) return "⚡ 低延迟自动（URL测速）";
        if ("🚥 故障转移".equals(selected)) return "🛡 故障转移";
        if ("🎯 全球直连".equals(selected)) return "🎯 全球直连";
        if ("🎛 负载均衡".equals(selected)) return "🎛 负载均衡";
        return "🔒 手动锁定";
    }

    private void renderNodeCard() {
        if (nodeCard == null || nodeRegionView == null) return;
        if ("off".equals(currentMode) && "stopped".equals(runtimeState)) {
            nodeLabelView.setText("当前节点");
            nodeLabelView.setTextColor(MUTED);
            nodeRegionView.setText("代理已关闭");
            nodeRegionView.setTextColor(MUTED);
            nodeNameView.setText("启动代理后显示当前出口节点");
            nodeDelayView.setText("-- ms");
            nodeDelayView.setTextColor(MUTED);
            nodeDelayView.setBackground(rounded(CARD_DARK, 10, CARD_STROKE, 1));
            nodeMetaView.setText("未连接代理内核");
            nodeAiView.setText("AI 线路：未启用");
            if (nodeSnapshot != null && nodeSnapshot.nodes != null) {
                nodeAllLink.setText("全部节点 " + nodeSnapshot.nodes.size() + " ›");
            }
            return;
        }
        NodeSnapshot snap = nodeSnapshot;
        if (snap == null || snap.main == null || snap.main.exit.isEmpty()) {
            nodeLabelView.setText("当前节点");
            nodeLabelView.setTextColor(MUTED);
            nodeRegionView.setText("读取节点信息…");
            nodeRegionView.setTextColor(TEXT);
            nodeNameView.setText("需要模块 2.3.0+ 与 Root 权限");
            nodeDelayView.setText("-- ms");
            nodeDelayView.setTextColor(MUTED);
            nodeDelayView.setBackground(rounded(CARD_DARK, 10, CARD_STROKE, 1));
            nodeMetaView.setText("协议 -- · 尚未测速");
            nodeAiView.setText("AI 线路：等待节点快照");
            nodeAllLink.setText("全部节点 ›");
            return;
        }
        RouteInfo main = snap.main;
        nodeLabelView.setText(strategyLabel(main));
        nodeLabelView.setTextColor(ACCENT);
        nodeRegionView.setTextColor(TEXT);
        nodeRegionView.setText(flagFor(main.region) + " " + main.region);
        nodeNameView.setText(main.exit);
        setDelayPill(main.delay, main.alive, main.hasHistory);
        boolean available = main.alive && ("DIRECT".equals(main.exit) || hasValidDelay(main.delay));
        nodeMetaView.setText("协议 " + typeLabel(main.type) + " · " + (available ? "● 可用" : "○ 不可用"));
        nodeAllLink.setText("全部节点 " + snap.nodes.size() + " ›");
        RouteInfo ai = snap.ai;
        if (ai == null || ai.exit.isEmpty()) {
            nodeAiView.setText("AI 线路：暂无信息");
        } else if (ai.exit.equals(main.exit)) {
            nodeAiView.setText("AI 线路：与当前出口相同");
        } else {
            nodeAiView.setText("AI 线路：" + flagFor(ai.region) + " " + ai.region + " · " + ai.exit + " · " + delayShort(ai.delay, ai.alive, ai.hasHistory));
        }
    }

    private static boolean hasValidDelay(int delay) {
        return ProbeStatus.validDelay(delay);
    }

    private static boolean selectable(NodeInfo n) {
        return ProbeStatus.selectable(n.delay, n.alive, n.hasHistory);
    }

    private void setDelayPill(int delay, boolean alive, boolean hasHistory) {
        ProbeStatus.State state = ProbeStatus.state(delay, alive, hasHistory);
        if (state == ProbeStatus.State.AVAILABLE) {
            int fg = delayColor(delay);
            int bg = delay <= 180 ? ACCENT_BG : (delay <= 400 ? WARN_BG : DANGER_BG);
            nodeDelayView.setText(delay + " ms");
            nodeDelayView.setTextColor(fg);
            nodeDelayView.setBackground(rounded(bg, 10, fg, 1));
        } else {
            boolean pending = state == ProbeStatus.State.PENDING;
            String text = ProbeStatus.label(delay, alive, hasHistory);
            int fg = pending ? WARN : DANGER;
            nodeDelayView.setText(text);
            nodeDelayView.setTextColor(fg);
            nodeDelayView.setBackground(rounded(pending ? WARN_BG : DANGER_BG, 10, fg, 1));
        }
    }

    private static int delayColor(int delay) {
        if (delay <= 0) return MUTED;
        if (delay <= 180) return ACCENT;
        if (delay <= 400) return WARN;
        return DANGER;
    }

    private static String delayShort(int delay, boolean alive, boolean hasHistory) {
        return ProbeStatus.label(delay, alive, hasHistory);
    }

    private static String typeLabel(String type) {
        if (type == null || type.isEmpty()) return "未知协议";
        String t = type.toLowerCase(Locale.ROOT);
        if (t.equals("vmess")) return "VMess";
        if (t.equals("vless")) return "VLESS";
        if (t.equals("hysteria2")) return "Hysteria2";
        if (t.equals("hysteria")) return "Hysteria";
        if (t.equals("anytls")) return "AnyTLS";
        if (t.equals("shadowsocks")) return "Shadowsocks";
        if (t.equals("shadowsocksr")) return "ShadowsocksR";
        if (t.equals("trojan")) return "Trojan";
        if (t.equals("wireguard")) return "WireGuard";
        if (t.equals("tuic")) return "TUIC";
        if (t.equals("direct")) return "DIRECT";
        return type;
    }

    private static String flagFor(String region) {
        if (region == null) return "🌐";
        switch (region) {
            case "日本": return "🇯🇵";
            case "新加坡": return "🇸🇬";
            case "香港": return "🇭🇰";
            case "澳门": return "🇲🇴";
            case "台湾": return "🇹🇼";
            case "美国": return "🇺🇸";
            case "英国": return "🇬🇧";
            case "韩国": return "🇰🇷";
            case "德国": return "🇩🇪";
            case "荷兰": return "🇳🇱";
            case "加拿大": return "🇨🇦";
            case "法国": return "🇫🇷";
            case "澳大利亚": return "🇦🇺";
            case "新西兰": return "🇳🇿";
            case "印度尼西亚": return "🇮🇩";
            case "印度": return "🇮🇳";
            case "马来西亚": return "🇲🇾";
            case "泰国": return "🇹🇭";
            case "越南": return "🇻🇳";
            case "土耳其": return "🇹🇷";
            case "俄罗斯": return "🇷🇺";
            case "尼日利亚": return "🇳🇬";
            default: return "🌐";
        }
    }

    private void addStrategyAction(LinearLayout parent, Dialog dialog, String target, String label) {
        if (target == null || target.isEmpty()) return;
        TextView action = textView(label, 12, ACCENT, true);
        action.setPadding(0, dp(6), 0, dp(3));
        action.setClickable(true);
        action.setFocusable(true);
        action.setOnClickListener(v -> {
            dialog.dismiss();
            performNodeSelect(target, true);
        });
        parent.addView(action);
    }

    private void performNodeSelect(final String target, final boolean strategyChoice) {
        if (nodeSelecting) return;
        if (target == null || target.trim().isEmpty()) return;
        nodeSelecting = true;
        Toast.makeText(this, strategyChoice ? "正在切换策略…" : "正在锁定节点…", Toast.LENGTH_SHORT).show();
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "ui-select-node", target + "\n");
            JSONObject result = extractJson(r.output);
            boolean ok = r.code == 0 && result != null && result.optBoolean("ok", false);
            NodeSnapshot snap = parseNodeSnapshot(runRoot(CTL + "ui-nodes", null).output);
            JSONObject status = extractJson(runRoot(CTL + "ui-status", null).output);
            String error = result == null ? "节点已失效或不在主选择列表中" : result.optString("error", "节点已失效或不在主选择列表中");
            main.post(() -> {
                nodeSelecting = false;
                if (destroyed) return;
                if (snap != null) {
                    nodeSnapshot = snap;
                    renderNodeCard();
                }
                if (status != null) applyStatus(status);
                if (ok) {
                    Toast.makeText(this, strategyChoice ? "已切换策略：" + target : "已手动锁定节点：" + target, Toast.LENGTH_SHORT).show();
                } else {
                    Toast.makeText(this, error, Toast.LENGTH_LONG).show();
                }
            });
        });
    }

    private void showAllNodesDialog() {
        NodeSnapshot snap = nodeSnapshot;
        if (snap == null || snap.nodes == null) return;
        final Dialog dialog = new Dialog(this);
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);

        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setBackground(rounded(CARD_DARK, 18, Color.parseColor("#B9D1FF"), 1));
        box.setPadding(dp(2), dp(2), dp(2), dp(2));

        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.VERTICAL);
        header.setPadding(dp(14), dp(14), dp(14), dp(8));
        TextView title = textView("全部节点 · " + snap.nodes.size(), 20, TEXT, true);
        header.addView(title);
        String currentLine = snap.main == null ? "当前出口：--" : "当前出口：" + flagFor(snap.main.region) + " " + snap.main.region + " · " + snap.main.exit + " · " + delayShort(snap.main.delay, snap.main.alive, snap.main.hasHistory);
        TextView sub = textView(currentLine, 12, MUTED, false);
        sub.setSingleLine(true);
        sub.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        subLp.topMargin = dp(6);
        header.addView(sub, subLp);
        TextView hint = textView("点击节点=手动锁定主出口；下方可选择原生自动策略。延迟为最近一次URL测速结果，每60秒刷新显示。", 10, MUTED, false);
        LinearLayout.LayoutParams hintLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        hintLp.topMargin = dp(4);
        header.addView(hint, hintLp);
        LinearLayout strategies = new LinearLayout(this);
        strategies.setOrientation(LinearLayout.VERTICAL);
        LinearLayout.LayoutParams strategiesLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        strategiesLp.topMargin = dp(6);
        header.addView(strategies, strategiesLp);
        addStrategyAction(strategies, dialog, snap.fast == null ? null : snap.fast.group, "⚡ 低延迟自动 · 原生 url-test，80ms 容差");
        addStrategyAction(strategies, dialog, snap.auto == null ? null : snap.auto.group, "♻️ 稳定回退 · 原生 fallback，按顺序故障回退");
        addStrategyAction(strategies, dialog, snap.failover == null ? null : snap.failover.group, "🛡 故障转移 · 当前节点失效才切换");
        box.addView(header);

        List<NodeInfo> sorted = new ArrayList<>(snap.nodes);
        String mainExitId = snap.main == null ? "" : snap.main.exitId;
        String aiExitId = snap.ai == null ? "" : snap.ai.exitId;
        Collections.sort(sorted, (a, b) -> {
            int ra = nodeRank(a, mainExitId, aiExitId);
            int rb = nodeRank(b, mainExitId, aiExitId);
            if (ra != rb) return Integer.compare(ra, rb);
            boolean da = selectable(a);
            boolean db = selectable(b);
            if (da != db) return da ? -1 : 1;
            if (da && a.delay != b.delay) return Integer.compare(a.delay, b.delay);
            int rc = a.region.compareTo(b.region);
            return rc != 0 ? rc : a.id.compareTo(b.id);
        });

        ListView list = new ListView(this);
        list.setDivider(null);
        list.setDividerHeight(0);
        list.setVerticalScrollBarEnabled(false);
        list.setSelector(new ColorDrawable(Color.TRANSPARENT));
        list.setBackgroundColor(Color.TRANSPARENT);
        list.setAdapter(new NodeAdapter(sorted, snap, dialog));
        box.addView(list, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        TextView close = textView("关闭", 14, ACCENT, true);
        close.setGravity(Gravity.CENTER);
        close.setPadding(dp(12), dp(12), dp(12), dp(14));
        close.setOnClickListener(v -> dialog.dismiss());
        box.addView(close, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        dialog.setContentView(box);
        dialog.show();
        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            int width = Math.round(getResources().getDisplayMetrics().widthPixels * 0.92f);
            int height = Math.round(getResources().getDisplayMetrics().heightPixels * 0.76f);
            window.setLayout(width, height);
            window.setGravity(Gravity.CENTER);
        }
    }

    private static int nodeRank(NodeInfo n, String mainExitId, String aiExitId) {
        boolean main = !mainExitId.isEmpty() && n.id.equals(mainExitId);
        boolean ai = !aiExitId.isEmpty() && n.id.equals(aiExitId);
        if (main) return ai ? 0 : 1;
        if (ai) return 2;
        return selectable(n) ? 3 : 4;
    }

    private class NodeAdapter extends BaseAdapter {
        private final List<NodeInfo> items;
        private final NodeSnapshot snap;
        private final Dialog dialog;

        NodeAdapter(List<NodeInfo> items, NodeSnapshot snap, Dialog dialog) {
            this.items = items;
            this.snap = snap;
            this.dialog = dialog;
        }

        @Override public int getCount() { return items.size(); }
        @Override public Object getItem(int position) { return items.get(position); }
        @Override public long getItemId(int position) { return position; }

        @Override
        public View getView(int position, View convertView, ViewGroup parent) {
            NodeInfo n = items.get(position);
            boolean isMain = snap.main != null && !snap.main.exitId.isEmpty() && n.id.equals(snap.main.exitId);
            boolean isAi = snap.ai != null && !snap.ai.exitId.isEmpty() && n.id.equals(snap.ai.exitId);

            LinearLayout row = new LinearLayout(MainActivity.this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(dp(13), dp(9), dp(13), dp(9));
            row.setBackgroundColor(isMain ? ROW_SELECTED : (isAi ? AI_BG : Color.TRANSPARENT));
            row.setClickable(true);
            row.setFocusable(true);
            row.setOnClickListener(v -> {
                if (!selectable(n)) {
                    Toast.makeText(MainActivity.this, "该节点当前不可用、测速失败/超时或尚未测速，已禁止手动选择", Toast.LENGTH_SHORT).show();
                    return;
                }
                dialog.dismiss();
                performNodeSelect(n.name, false);
            });
            if (!selectable(n)) row.setAlpha(0.62f);

            TextView flag = textView(flagFor(n.region), 23, TEXT, false);
            flag.setGravity(Gravity.CENTER);
            row.addView(flag, new LinearLayout.LayoutParams(dp(44), dp(42)));

            LinearLayout textCol = new LinearLayout(MainActivity.this);
            textCol.setOrientation(LinearLayout.VERTICAL);
            // n.name is Mihomo's real node name and already carries the
            // "[provider_id|display_name] " prefix emitted by runtime.awk.
            TextView name = textView(n.name, 14, TEXT, true);
            name.setSingleLine(true);
            name.setEllipsize(TextUtils.TruncateAt.END);
            ProbeStatus.State state = ProbeStatus.state(n.delay, n.alive, n.hasHistory);
            String stateText;
            if (state == ProbeStatus.State.AVAILABLE) stateText = "当前可用";
            else if (state == ProbeStatus.State.FAILED) stateText = "Mihomo 报告存活 · 最近测速失败/超时";
            else if (state == ProbeStatus.State.PENDING) stateText = "Mihomo 报告存活 · 待测速";
            else stateText = n.hasHistory ? "当前不可用 · 有历史测速记录" : "当前不可用";
            TextView meta = textView(n.region + " · " + typeLabel(n.type) + " · " + stateText, 11, MUTED, false);
            LinearLayout.LayoutParams metaLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            metaLp.topMargin = dp(3);
            textCol.addView(name);
            textCol.addView(meta, metaLp);
            LinearLayout.LayoutParams colLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
            colLp.setMargins(dp(4), 0, dp(8), 0);
            row.addView(textCol, colLp);

            LinearLayout right = new LinearLayout(MainActivity.this);
            right.setOrientation(LinearLayout.VERTICAL);
            right.setGravity(Gravity.END);
            right.setMinimumWidth(dp(72));
            String delayLabel = ProbeStatus.label(n.delay, n.alive, n.hasHistory);
            int delayFg = state == ProbeStatus.State.AVAILABLE ? delayColor(n.delay) : (state == ProbeStatus.State.PENDING ? WARN : DANGER);
            TextView delay = textView(delayLabel, 13, delayFg, true);
            delay.setGravity(Gravity.END);
            delay.setSingleLine(true);
            right.addView(delay);
            String tags = "";
            if (isMain) tags = "当前";
            if (isAi) tags = tags.isEmpty() ? "AI" : tags + " · AI";
            TextView tag = textView(tags, 10, isMain ? ACCENT : Color.parseColor("#2563EB"), true);
            tag.setGravity(Gravity.END);
            tag.setSingleLine(true);
            LinearLayout.LayoutParams tagLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            tagLp.topMargin = dp(3);
            right.addView(tag, tagLp);
            row.addView(right, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            return row;
        }
    }

    private static RouteInfo parseRoute(JSONObject o) {
        if (o == null) return null;
        RouteInfo r = new RouteInfo();
        r.group = o.optString("group", "");
        r.selected = o.optString("selected", "");
        r.exit = o.optString("exit", "");
        r.exitId = o.optString("exitId", "");
        r.type = o.optString("type", "");
        r.region = o.optString("region", "其他");
        r.delay = o.optInt("delay", -1);
        r.alive = o.optBoolean("alive", false);
        r.hasHistory = o.optBoolean("hasHistory", r.delay >= 0);
        return r;
    }

    private static NodeSnapshot parseNodeSnapshot(String text) {
        JSONObject root = extractJson(text);
        if (root == null || !root.has("main") || !root.has("nodes")) return null;
        try {
            NodeSnapshot s = new NodeSnapshot();
            s.main = parseRoute(root.optJSONObject("main"));
            s.auto = parseRoute(root.optJSONObject("auto"));
            s.fast = parseRoute(root.optJSONObject("fast"));
            s.failover = parseRoute(root.optJSONObject("failover"));
            s.ai = parseRoute(root.optJSONObject("ai"));
            if (s.main == null) return null;
            s.providers = new ArrayList<>();
            JSONArray providers = root.optJSONArray("providers");
            if (providers != null) {
                for (int i = 0; i < providers.length(); i++) {
                    JSONObject o = providers.optJSONObject(i);
                    if (o == null) continue;
                    ProviderStat p = new ProviderStat();
                    p.id = o.optString("id", "");
                    p.count = o.optInt("count", 0);
                    p.alive = o.optInt("alive", 0);
                    if (!p.id.isEmpty()) s.providers.add(p);
                }
            }
            s.nodes = new ArrayList<>();
            JSONArray arr = root.optJSONArray("nodes");
            if (arr != null) {
                for (int i = 0; i < arr.length(); i++) {
                    JSONObject o = arr.optJSONObject(i);
                    if (o == null) continue;
                    NodeInfo n = new NodeInfo();
                    n.id = o.optString("id", "");
                    n.provider = o.optString("provider", "");
                    n.name = o.optString("name", "");
                    n.type = o.optString("type", "");
                    n.region = o.optString("region", "其他");
                    n.delay = o.optInt("delay", -1);
                    n.alive = o.optBoolean("alive", false);
                    n.hasHistory = o.optBoolean("hasHistory", n.delay >= 0);
                    if (!n.name.isEmpty()) s.nodes.add(n);
                }
            }
            return s;
        } catch (Exception e) {
            return null;
        }
    }

    private static List<AirportInfo> parseAirportList(String text) {
        List<AirportInfo> out = new ArrayList<>();
        JSONObject root = extractJson(text);
        if (root == null) return out;
        try {
            JSONArray arr = root.optJSONArray("airports");
            if (arr == null) return out;
            for (int i = 0; i < arr.length(); i++) {
                JSONObject o = arr.optJSONObject(i);
                if (o == null) continue;
                AirportInfo a = new AirportInfo();
                a.id = o.optString("id", "");
                a.name = o.optString("name", a.id);
                if (!a.id.isEmpty()) out.add(a);
            }
        } catch (Exception ignored) { }
        return out;
    }

    private void renderAirportsEntry() {
        if (airportsEntrySub == null) return;
        if (!airportsLoaded) {
            airportsEntrySub.setText("正在读取机场订阅…");
            return;
        }
        if (airportList.isEmpty()) {
            airportsEntrySub.setText("暂无机场订阅 · 点击管理");
            return;
        }
        StringBuilder names = new StringBuilder();
        for (int i = 0; i < airportList.size(); i++) {
            if (i > 0) names.append(" · ");
            AirportInfo a = airportList.get(i);
            names.append(a.name);
            ProviderStat p = providerStat(a.id);
            if (p != null) names.append(" ").append(p.alive).append("/").append(p.count);
        }
        airportsEntrySub.setText(airportList.size() + " 个机场 · 可用/总数 " + names);
    }

    private ProviderStat providerStat(String id) {
        NodeSnapshot snap = nodeSnapshot;
        if (snap == null || snap.providers == null) return null;
        for (ProviderStat p : snap.providers) if (p.id.equals(id)) return p;
        return null;
    }

    private String airportStatusText(AirportInfo a, int[] colorOut) {
        AirportCheck chk = airportChecks.get(a.id);
        if (airportBusy && chk != null && "busy".equals(chk.kind)) {
            colorOut[0] = WARN;
            return chk.text;
        }
        ProviderStat p = providerStat(a.id);
        if (p != null) {
            if (p.count > 0) {
                String counts = p.alive + " 个可用 / " + p.count + " 个节点";
                if (chk != null && "fail".equals(chk.kind)) {
                    colorOut[0] = DANGER;
                    return "刷新失败 · " + counts;
                }
                if (chk != null && "warn".equals(chk.kind)) {
                    colorOut[0] = WARN;
                    return "部分成功 · " + counts;
                }
                colorOut[0] = ACCENT;
                return counts;
            }
            colorOut[0] = DANGER;
            return "0 个节点 · 暂无可用节点";
        }
        if (chk != null) {
            colorOut[0] = "ok".equals(chk.kind) ? ACCENT : ("warn".equals(chk.kind) ? WARN : DANGER);
            return chk.text;
        }
        colorOut[0] = MUTED;
        return "点击「更新 / 检测」查询";
    }

    private TextView airportButton(String label, int bg, int fg) {
        TextView b = textView(label, 12, fg, true);
        b.setGravity(Gravity.CENTER);
        b.setPadding(dp(13), dp(7), dp(13), dp(7));
        b.setBackground(rounded(bg, 9, CARD_STROKE, bg == CARD || bg == DANGER_BG ? 1 : 0));
        b.setClickable(true);
        b.setFocusable(true);
        return b;
    }

    private void showAirportsDialog() {
        if (airportBusy) {
            Toast.makeText(this, "正在处理机场订阅，请稍候…", Toast.LENGTH_SHORT).show();
            return;
        }
        final Dialog dialog = new Dialog(this);
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setBackground(rounded(CARD, 18, CARD_STROKE, 1));
        box.setPadding(dp(16), dp(16), dp(16), dp(12));

        LinearLayout titleRow = new LinearLayout(this);
        titleRow.setOrientation(LinearLayout.HORIZONTAL);
        titleRow.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = textView("机场订阅 · " + airportList.size(), 20, TEXT, true);
        titleRow.addView(title, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        TextView addTop = airportButton("＋ 添加机场", ACCENT_BG, ACCENT);
        addTop.setOnClickListener(v -> { dialog.dismiss(); showAddAirportDialog(); });
        titleRow.addView(addTop);
        box.addView(titleRow);

        TextView hint = textView("订阅链接只保存在本机 root 私有文件，不会回显到界面或日志。更新时同时刷新稳定池与 AI 池。", 11, MUTED, false);
        LinearLayout.LayoutParams hintLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        hintLp.topMargin = dp(8);
        box.addView(hint, hintLp);

        TextView refreshAll = airportButton("全部更新并检测", ACCENT, ACCENT_DARK);
        refreshAll.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams raLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        raLp.topMargin = dp(10);
        refreshAll.setOnClickListener(v -> { dialog.dismiss(); performAirportRefreshAll(); });
        box.addView(refreshAll, raLp);

        ScrollView scroll = new ScrollView(this);
        scroll.setVerticalScrollBarEnabled(false);
        LinearLayout rows = new LinearLayout(this);
        rows.setOrientation(LinearLayout.VERTICAL);
        scroll.addView(rows);
        if (airportList.isEmpty()) {
            TextView empty = textView("暂无机场订阅，点击右上角「添加机场」。", 13, MUTED, false);
            empty.setGravity(Gravity.CENTER);
            empty.setPadding(0, dp(30), 0, dp(30));
            rows.addView(empty);
        }
        for (AirportInfo a : airportList) {
            LinearLayout card = new LinearLayout(this);
            card.setOrientation(LinearLayout.VERTICAL);
            card.setPadding(dp(12), dp(11), dp(12), dp(10));
            card.setBackground(rounded(CARD_DARK, 12, CARD_STROKE, 1));
            LinearLayout.LayoutParams cardLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            cardLp.topMargin = dp(9);
            rows.addView(card, cardLp);

            LinearLayout top = new LinearLayout(this);
            top.setOrientation(LinearLayout.HORIZONTAL);
            top.setGravity(Gravity.CENTER_VERTICAL);
            LinearLayout nameCol = new LinearLayout(this);
            nameCol.setOrientation(LinearLayout.VERTICAL);
            TextView name = textView(a.name, 16, TEXT, true);
            TextView idv = textView(a.id + " · 订阅链接已隐藏", 10.5f, MUTED, false);
            LinearLayout.LayoutParams idLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            idLp.topMargin = dp(3);
            nameCol.addView(name);
            nameCol.addView(idv, idLp);
            top.addView(nameCol, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

            int[] statusColor = new int[1];
            String statusText = airportStatusText(a, statusColor);
            TextView status = textView(statusText, 11, statusColor[0], true);
            status.setSingleLine(true);
            status.setGravity(Gravity.CENTER);
            top.addView(status);
            card.addView(top);

            LinearLayout actions = new LinearLayout(this);
            actions.setOrientation(LinearLayout.HORIZONTAL);
            actions.setGravity(Gravity.END);
            LinearLayout.LayoutParams actLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            actLp.topMargin = dp(8);
            TextView refresh = airportButton("更新 / 检测", ACCENT_BG, ACCENT);
            refresh.setOnClickListener(v -> { dialog.dismiss(); performAirportRefresh(a.id); });
            actions.addView(refresh);
            TextView delete = airportButton("删除", DANGER_BG, DANGER);
            LinearLayout.LayoutParams delLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            delLp.setMargins(dp(8), 0, 0, 0);
            delete.setOnClickListener(v -> showDeleteAirportDialog(a, dialog));
            actions.addView(delete, delLp);
            card.addView(actions, actLp);
        }
        LinearLayout.LayoutParams scrollLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f);
        scrollLp.topMargin = dp(4);
        box.addView(scroll, scrollLp);

        TextView close = textView("关闭", 14, ACCENT, true);
        close.setGravity(Gravity.CENTER);
        close.setPadding(dp(12), dp(12), dp(12), dp(8));
        close.setOnClickListener(v -> dialog.dismiss());
        box.addView(close, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        dialog.setContentView(box);
        dialog.show();
        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            window.setLayout(Math.round(getResources().getDisplayMetrics().widthPixels * 0.93f),
                    Math.round(getResources().getDisplayMetrics().heightPixels * 0.72f));
            window.setGravity(Gravity.CENTER);
        }
    }

    private EditText airportInput(String hint, int inputType) {
        EditText e = new EditText(this);
        e.setHint(hint);
        e.setHintTextColor(MUTED);
        e.setTextColor(TEXT);
        e.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        e.setSingleLine(true);
        e.setInputType(inputType);
        e.setBackground(rounded(CARD_DARK, 10, CARD_STROKE, 1));
        e.setPadding(dp(12), dp(11), dp(12), dp(11));
        return e;
    }

    private void showAddAirportDialog() {
        final Dialog dialog = new Dialog(this);
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setBackground(rounded(CARD, 18, CARD_STROKE, 1));
        box.setPadding(dp(18), dp(17), dp(18), dp(12));
        box.addView(textView("添加机场订阅", 20, TEXT, true));
        TextView hint = textView("填写显示名称和完整 Clash 订阅 URL（仅 HTTPS）。订阅链接提交后不在界面回显。", 11, MUTED, false);
        LinearLayout.LayoutParams hintLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        hintLp.topMargin = dp(7);
        box.addView(hint, hintLp);
        box.addView(textView("机场名称", 12, TEXT, true), new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        final EditText nameInput = airportInput("例如：我的新机场", InputType.TYPE_CLASS_TEXT);
        LinearLayout.LayoutParams inLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        inLp.topMargin = dp(6);
        box.addView(nameInput, inLp);
        TextView urlLabel = textView("订阅 URL", 12, TEXT, true);
        LinearLayout.LayoutParams ulLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        ulLp.topMargin = dp(12);
        box.addView(urlLabel, ulLp);
        final EditText urlInput = airportInput("https://…", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        box.addView(urlInput, inLp);
        LinearLayout buttons = new LinearLayout(this);
        buttons.setOrientation(LinearLayout.HORIZONTAL);
        buttons.setGravity(Gravity.END);
        LinearLayout.LayoutParams btnRowLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        btnRowLp.topMargin = dp(14);
        TextView cancel = airportButton("取消", CARD, TEXT);
        cancel.setOnClickListener(v -> { dialog.dismiss(); showAirportsDialog(); });
        buttons.addView(cancel);
        TextView save = airportButton("添加并验证", ACCENT, ACCENT_DARK);
        LinearLayout.LayoutParams saveLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        saveLp.setMargins(dp(8), 0, 0, 0);
        save.setOnClickListener(v -> {
            String name = nameInput.getText().toString().trim();
            String url = urlInput.getText().toString().trim();
            if (name.isEmpty() || name.length() > 40) {
                Toast.makeText(this, "机场名称长度应为 1–40 个字符", Toast.LENGTH_SHORT).show();
                return;
            }
            if (!url.startsWith("https://") || url.length() > 2048 || url.matches(".*\\s.*")) {
                Toast.makeText(this, "请输入合法的 https:// 订阅链接", Toast.LENGTH_SHORT).show();
                return;
            }
            dialog.dismiss();
            performAirportAdd(name, url);
        });
        buttons.addView(save, saveLp);
        box.addView(buttons, btnRowLp);
        dialog.setContentView(box);
        dialog.show();
        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            window.setLayout(Math.round(getResources().getDisplayMetrics().widthPixels * 0.9f), ViewGroup.LayoutParams.WRAP_CONTENT);
            window.setGravity(Gravity.CENTER);
        }
    }

    private void showDeleteAirportDialog(AirportInfo a, Dialog parent) {
        final Dialog dialog = new Dialog(this);
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setBackground(rounded(CARD, 18, CARD_STROKE, 1));
        box.setPadding(dp(18), dp(17), dp(18), dp(12));
        box.addView(textView("删除机场订阅", 20, TEXT, true));
        TextView msg = textView("确定删除「" + a.name + "」？将移除它的节点、稳定池与 AI 池副本并重启内核，其它机场不受影响。", 13, Color.parseColor("#475569"), false);
        LinearLayout.LayoutParams msgLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        msgLp.topMargin = dp(9);
        box.addView(msg, msgLp);
        LinearLayout buttons = new LinearLayout(this);
        buttons.setGravity(Gravity.END);
        LinearLayout.LayoutParams btnLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        btnLp.topMargin = dp(14);
        TextView cancel = airportButton("取消", CARD, TEXT);
        cancel.setOnClickListener(v -> dialog.dismiss());
        buttons.addView(cancel);
        TextView del = airportButton("确认删除", DANGER_BG, DANGER);
        LinearLayout.LayoutParams delLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        delLp.setMargins(dp(8), 0, 0, 0);
        del.setOnClickListener(v -> {
            dialog.dismiss();
            if (parent != null) parent.dismiss();
            performAirportDelete(a);
        });
        buttons.addView(del, delLp);
        box.addView(buttons, btnLp);
        dialog.setContentView(box);
        dialog.show();
        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            window.setLayout(Math.round(getResources().getDisplayMetrics().widthPixels * 0.88f), ViewGroup.LayoutParams.WRAP_CONTENT);
            window.setGravity(Gravity.CENTER);
        }
    }

    private AirportCheck airportCheckFromResponse(JSONObject j) {
        if (j == null) return new AirportCheck("fail", "全部失败 · 未返回 Provider 刷新结果");
        // One airport owns one provider. Keep the counters generic so a
        // backend reporting more refresh units still shows partial status.
        boolean ok = j.optBoolean("ok", false);
        boolean full = j.optBoolean("full", false);
        int total = Math.max(0, j.optInt("total", 0));
        int refreshed = Math.max(0, j.optInt("refreshed", 0));
        String marks = "已刷新 " + refreshed + "/" + total + " 个 Provider";
        if (ok && full && total > 0 && refreshed == total) return new AirportCheck("ok", "全部成功 · " + marks);
        if (refreshed > 0) return new AirportCheck("warn", "部分成功 · " + marks);
        String error = j.optString("error", "");
        return new AirportCheck("fail", "全部失败 · " + marks + (error.isEmpty() ? "" : " · " + error));
    }

    private void performAirportRefresh(final String id) {
        if (airportBusy) return;
        airportBusy = true;
        airportChecks.put(id, new AirportCheck("busy", "更新检测中…"));
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "airport-refresh " + id, null);
            JSONObject j = extractJson(r.output);
            boolean ok = r.code == 0 && j != null && j.optBoolean("ok", false);
            AirportCheck chk = airportCheckFromResponse(j);
            RootResult nr = runRoot(CTL + "ui-nodes", null);
            NodeSnapshot snap = parseNodeSnapshot(nr.output);
            final AirportCheck result = chk;
            final boolean success = ok;
            main.post(() -> {
                airportBusy = false;
                airportChecks.put(id, result);
                if (snap != null) { nodeSnapshot = snap; renderAirportsEntry(); renderNodeCard(); }
                Toast.makeText(this, success ? "机场更新/检测完成" : result.text, Toast.LENGTH_SHORT).show();
                if (!destroyed && !isFinishing()) showAirportsDialog();
            });
        });
    }

    private void performAirportRefreshAll() {
        if (airportBusy || airportList.isEmpty()) return;
        airportBusy = true;
        final List<AirportInfo> targets = new ArrayList<>(airportList);
        for (AirportInfo a : targets) airportChecks.put(a.id, new AirportCheck("busy", "更新检测中…"));
        Toast.makeText(this, "正在更新并检测全部机场…", Toast.LENGTH_SHORT).show();
        executor.execute(() -> {
            int okCount = 0;
            for (AirportInfo a : targets) {
                RootResult r = runRoot(CTL + "airport-refresh " + a.id, null);
                JSONObject j = extractJson(r.output);
                boolean ok = r.code == 0 && j != null && j.optBoolean("ok", false);
                if (ok) okCount++;
                AirportCheck chk = airportCheckFromResponse(j);
                airportChecks.put(a.id, chk);
                main.post(() -> { if (!destroyed) airportsEntrySub.setText(airportList.size() + " 个机场 · 正在检测…"); });
            }
            RootResult nr = runRoot(CTL + "ui-nodes", null);
            NodeSnapshot snap = parseNodeSnapshot(nr.output);
            final int successes = okCount;
            main.post(() -> {
                airportBusy = false;
                if (snap != null) { nodeSnapshot = snap; renderNodeCard(); }
                renderAirportsEntry();
                Toast.makeText(this, "机场检测完成：" + successes + "/" + targets.size() + " 个可用", Toast.LENGTH_SHORT).show();
                if (!destroyed && !isFinishing()) showAirportsDialog();
            });
        });
    }

    private void performAirportDelete(final AirportInfo a) {
        if (airportBusy) return;
        airportBusy = true;
        Toast.makeText(this, "正在删除 " + a.name + "…", Toast.LENGTH_SHORT).show();
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "airport-delete " + a.id, null);
            JSONObject j = extractJson(r.output);
            boolean ok = r.code == 0 && j != null && j.optBoolean("ok", false);
            List<AirportInfo> list = airportList;
            NodeSnapshot snap = null;
            if (ok) {
                list = parseAirportList(runRoot(CTL + "airports-list", null).output);
                snap = parseNodeSnapshot(runRoot(CTL + "ui-nodes", null).output);
            }
            final boolean success = ok;
            final List<AirportInfo> newList = list;
            final NodeSnapshot newSnap = snap;
            main.post(() -> {
                airportBusy = false;
                if (success) {
                    airportList.clear();
                    airportList.addAll(newList);
                    airportsLoaded = true;
                    airportChecks.remove(a.id);
                    if (newSnap != null) { nodeSnapshot = newSnap; renderNodeCard(); }
                    renderAirportsEntry();
                    Toast.makeText(this, "已删除机场：" + a.name, Toast.LENGTH_SHORT).show();
                } else {
                    String err = j == null ? "删除失败" : j.optString("error", "删除失败");
                    Toast.makeText(this, err, Toast.LENGTH_LONG).show();
                }
                if (!destroyed && !isFinishing()) showAirportsDialog();
            });
        });
    }

    private void performAirportAdd(final String name, final String url) {
        if (airportBusy) return;
        airportBusy = true;
        Toast.makeText(this, "正在添加并验证机场订阅…", Toast.LENGTH_SHORT).show();
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "airport-add", name + "\n" + url + "\n");
            JSONObject j = extractJson(r.output);
            boolean ok = r.code == 0 && j != null && j.optBoolean("ok", false);
            String newId = ok ? j.optString("id", "") : "";
            AirportCheck chk = null;
            if (ok && !newId.isEmpty()) {
                RootResult rr = runRoot(CTL + "airport-refresh " + newId, null);
                JSONObject rj = extractJson(rr.output);
                chk = airportCheckFromResponse(rj);
            }
            List<AirportInfo> list = parseAirportList(runRoot(CTL + "airports-list", null).output);
            NodeSnapshot snap = parseNodeSnapshot(runRoot(CTL + "ui-nodes", null).output);
            final boolean success = ok;
            final String addedId = newId;
            final AirportCheck finalChk = chk;
            final List<AirportInfo> newList = list;
            final NodeSnapshot newSnap = snap;
            main.post(() -> {
                airportBusy = false;
                if (success) {
                    airportList.clear();
                    airportList.addAll(newList);
                    airportsLoaded = true;
                    if (finalChk != null) airportChecks.put(addedId, finalChk);
                    if (newSnap != null) { nodeSnapshot = newSnap; renderNodeCard(); }
                    renderAirportsEntry();
                    Toast.makeText(this, "机场已添加并完成首次检测", Toast.LENGTH_SHORT).show();
                } else {
                    String err = j == null ? "添加失败" : j.optString("error", "添加失败");
                    Toast.makeText(this, err, Toast.LENGTH_LONG).show();
                }
                if (!destroyed && !isFinishing()) showAirportsDialog();
            });
        });
    }

    private void stopStatusBreath() {
        if (statusBreath != null) {
            statusBreath.cancel();
            statusBreath = null;
        }
        if (statusDot != null) {
            statusDot.setAlpha(1f);
            statusDot.setScaleX(1f);
            statusDot.setScaleY(1f);
        }
    }

    private void startStatusBreath() {
        if (statusDot == null || statusBreath != null) return;
        statusBreath = ValueAnimator.ofFloat(1f, 0.28f);
        statusBreath.setDuration(1100L);
        statusBreath.setRepeatCount(ValueAnimator.INFINITE);
        statusBreath.setRepeatMode(ValueAnimator.REVERSE);
        statusBreath.setInterpolator(new AccelerateDecelerateInterpolator());
        statusBreath.addUpdateListener(animation -> {
            float value = (float) animation.getAnimatedValue();
            statusDot.setAlpha(value);
            float scale = 0.9f + 0.1f * value;
            statusDot.setScaleX(scale);
            statusDot.setScaleY(scale);
        });
        statusBreath.start();
    }

    private void setStatusIndicator(String label, int textColor, int dotColor, boolean breathing) {
        if (statusPillText == null || statusDot == null) return;
        stopStatusBreath();
        statusPillText.setText(label);
        statusPillText.setTextColor(textColor);
        // Top-right status text sits directly on the pure-white page: no border,
        // no tinted capsule background.
        statusPill.setBackground(rounded(CARD, 20, CARD, 0));
        GradientDrawable dot = new GradientDrawable();
        dot.setShape(GradientDrawable.OVAL);
        dot.setColor(dotColor);
        statusDot.setBackground(dot);
        if (breathing) startStatusBreath();
    }

    private void applyStatus(JSONObject j) {
        runtimeState = j.optString("runtimeState", "stopped");
        enabled = j.optBoolean("enabled", false);
        mihomoRunning = j.optBoolean("mihomoRunning", false);
        rulesIntact = j.optBoolean("rulesIntact", false);
        String newMode = j.optString("mode", "off");
        currentMode = newMode;
        reportedWhitelistCount = j.optInt("whitelistCount", reportedWhitelistCount);
        lastError = j.optString("lastError", "");

        boolean running = enabled && mihomoRunning && "active".equals(runtimeState);
        if (running) {
            setStatusIndicator("运行中", ACCENT, BREATH_GREEN, true);
        } else if ("off".equals(currentMode) && "stopped".equals(runtimeState)) {
            setStatusIndicator("已关闭", MUTED, Color.parseColor("#94A3B8"), false);
        } else {
            setStatusIndicator("异常", DANGER, DANGER, false);
        }

        String detail;
        if ("whitelist".equals(currentMode)) {
            int count = appsLoaded ? countChecked() : reportedWhitelistCount;
            detail = running ? "分应用代理运行中 · 白名单 " + count + " 个应用" : (running ? "" : "分应用代理未运行" + (runtimeState.equals("error") ? " · 请查看错误" : ""));
        } else if ("global".equals(currentMode)) {
            detail = running ? "全局代理运行中 · 所有普通应用经代理出口" : "全局代理未运行" + (runtimeState.equals("error") ? " · 请查看错误" : "");
        } else if ("off".equals(currentMode)) {
            detail = "代理已关闭 · 直接联网";
        } else {
            detail = (running ? "自定义模式运行中" : "自定义模式未运行") + " · " + j.optString("appMode", "") + "/" + j.optString("proxyMode", "");
        }
        statusDetail.setText(detail);

        String err = lastError == null ? "" : lastError.trim();
        if (!err.isEmpty() || "error".equals(runtimeState)) {
            if (err.isEmpty()) err = "内核或规则未处于正常状态";
            if (err.length() > 260) err = err.substring(0, 260) + "…";
            errorLine.setText(err);
            errorLine.setVisibility(View.VISIBLE);
        } else {
            errorLine.setVisibility(View.GONE);
        }
        updateModeCards();
        updateCounts();
    }

    private void showConnectionError(String raw) {
        String msg = raw == null ? "" : raw.trim();
        if (msg.length() > 220) msg = msg.substring(0, 220) + "…";
        setStatusIndicator("未连接", DANGER, DANGER, false);
        statusDetail.setText("无法读取模块状态，请确认已安装 TProxy Meta 并授予 Root 权限");
        errorLine.setText(msg.isEmpty() ? "ctl.sh 没有返回状态" : msg);
        errorLine.setVisibility(View.VISIBLE);
    }

    private void onModeClicked(String mode) {
        if (busy) return;
        boolean running = enabled && mihomoRunning && "active".equals(runtimeState);
        if (mode.equals(currentMode) && running) {
            String label = "off".equals(mode) ? "代理已经关闭" : ("whitelist".equals(mode) ? "已经是分应用代理" : "已经是全局代理");
            Toast.makeText(this, label, Toast.LENGTH_SHORT).show();
            refreshStatus();
            return;
        }
        setBusy(true);
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "mode " + mode, null);
            JSONObject j = extractJson(r.output);
            main.post(() -> {
                setBusy(false);
                if (j != null) applyStatus(j);
                boolean applied = r.code == 0 && j != null && ModeResult.isApplied(
                        mode,
                        j.optString("mode", ""),
                        j.optBoolean("enabled", false),
                        j.optBoolean("mihomoRunning", false),
                        j.optString("runtimeState", ""),
                        j.optBoolean("rulesIntact", false));
                if (applied) {
                    Toast.makeText(this, ModeResult.successMessage(mode), Toast.LENGTH_SHORT).show();
                    refreshNodes(false);
                } else {
                    String msg = r.output == null ? "" : r.output.trim();
                    if (msg.length() > 180) msg = msg.substring(0, 180) + "…";
                    Toast.makeText(this, "切换失败：" + (msg.isEmpty() ? "退出码 " + r.code : msg), Toast.LENGTH_LONG).show();
                    if (j == null) showConnectionError(r.output);
                }
                updateBottomBar();
            });
        });
    }

    private void updateModeCards() {
        for (ModeCard card : modeCards) {
            boolean selected = card.mode.equals(currentMode);
            card.view.setAlpha(busy ? 0.55f : 1f);
            card.view.setBackground(rounded(selected ? ACCENT_BG : CARD, 14, selected ? ACCENT : CARD_STROKE, selected ? 2 : 1));
            card.title.setTextColor(selected ? Color.parseColor("#1E3A8A") : TEXT);
        }
    }

    private void setBusy(boolean b) {
        busy = b;
        progress.setVisibility(b ? View.VISIBLE : View.GONE);
        updateModeCards();
        updateBottomBar();
    }

    // ---------------------------------------------------------------------
    // Whitelist editor
    // ---------------------------------------------------------------------

    private List<AppItem> loadInstalledApps(Set<String> whitelist) {
        PackageManager pm = getPackageManager();
        List<ApplicationInfo> infos;
        try {
            infos = pm.getInstalledApplications(PackageManager.GET_META_DATA);
        } catch (Exception e) {
            infos = Collections.emptyList();
        }
        List<AppItem> result = new ArrayList<>();
        String self = getPackageName();
        for (ApplicationInfo ai : infos) {
            if (ai == null || ai.packageName == null || self.equals(ai.packageName)) continue;
            AppItem item = new AppItem();
            item.info = ai;
            item.packageName = ai.packageName;
            try {
                CharSequence label = ai.loadLabel(pm);
                item.label = label == null ? ai.packageName : label.toString();
            } catch (Exception e) {
                item.label = ai.packageName;
            }
            try {
                item.icon = ai.loadIcon(pm);
            } catch (Exception ignored) { }
            item.system = (ai.flags & ApplicationInfo.FLAG_SYSTEM) != 0;
            item.checked = whitelist.contains(item.packageName);
            result.add(item);
        }
        final Collator collator = Collator.getInstance(Locale.CHINA);
        Collections.sort(result, (a, b) -> collator.compare(a.label, b.label));
        return result;
    }

    private int countChecked() {
        int n = 0;
        for (AppItem a : allApps) if (a.checked) n++;
        return n;
    }

    private void updateCounts() {
        if (selectedCountView != null) {
            selectedCountView.setText("已选 " + countChecked());
        }
    }

    private boolean hasUnsavedChanges() {
        if (!appsLoaded) return dirty;
        int selected = 0;
        for (AppItem a : allApps) {
            boolean was = baselineWhitelist.contains(a.packageName);
            if (a.checked != was) return true;
            if (a.checked) selected++;
        }
        if (selected != baselineWhitelist.size()) return true;
        return dirty;
    }

    private void updateBottomBar() {
        if (dirtyView == null) return;
        boolean unsaved = hasUnsavedChanges();
        if (!appsLoaded) {
            dirtyView.setText("读取白名单…");
            dirtyView.setTextColor(MUTED);
        } else if (unsaved) {
            dirtyView.setText("● 有未保存更改");
            dirtyView.setTextColor(WARN);
        } else {
            dirtyView.setText("白名单已保存");
            dirtyView.setTextColor(MUTED);
        }
        saveButton.setAlpha((!busy && appsLoaded && unsaved) ? 1f : 0.42f);
        selectVisibleButton.setAlpha(busy || !appsLoaded ? 0.42f : 1f);
        clearVisibleButton.setAlpha(busy || !appsLoaded ? 0.42f : 1f);
    }

    private List<AppItem> filteredItems() {
        String q = searchInput == null ? "" : searchInput.getText().toString().trim().toLowerCase(Locale.ROOT);
        boolean only = onlySelectedBox != null && onlySelectedBox.isChecked();
        List<AppItem> out = new ArrayList<>();
        for (AppItem a : allApps) {
            if (only && !a.checked) continue;
            if (!q.isEmpty()) {
                String label = a.label == null ? "" : a.label.toLowerCase(Locale.ROOT);
                String pkg = a.packageName == null ? "" : a.packageName.toLowerCase(Locale.ROOT);
                if (!label.contains(q) && !pkg.contains(q)) continue;
            }
            out.add(a);
        }
        return out;
    }

    private void refreshFilter() {
        if (adapter == null) return;
        List<AppItem> filtered = filteredItems();
        adapter.setItems(filtered);
        updateCounts();
        updateBottomBar();
        if (!appsLoaded) {
            emptyView.setText("正在加载应用列表…");
            emptyView.setVisibility(View.VISIBLE);
        } else if (filtered.isEmpty()) {
            String msg = onlySelectedBox != null && onlySelectedBox.isChecked() ? "还没有已选应用" : "没有匹配的应用";
            emptyView.setText(msg);
            emptyView.setVisibility(View.VISIBLE);
        } else {
            emptyView.setVisibility(View.GONE);
        }
    }

    private void onItemToggled(AppItem item) {
        if (busy) return;
        item.checked = !item.checked;
        dirty = true;
        if (onlySelectedBox.isChecked()) {
            refreshFilter();
        } else {
            adapter.notifyDataSetChanged();
            updateCounts();
            updateBottomBar();
        }
    }

    private void setVisibleChecked(boolean checked) {
        if (busy || !appsLoaded) return;
        List<AppItem> visible = adapter.getItems();
        if (visible.isEmpty()) {
            Toast.makeText(this, "当前列表为空", Toast.LENGTH_SHORT).show();
            return;
        }
        for (AppItem a : visible) a.checked = checked;
        dirty = true;
        if (checked && onlySelectedBox.isChecked()) {
            refreshFilter();
        } else if (!checked && onlySelectedBox.isChecked()) {
            refreshFilter();
        } else {
            adapter.notifyDataSetChanged();
            updateCounts();
            updateBottomBar();
        }
    }

    private void saveWhitelist() {
        if (busy || !appsLoaded) return;
        if (!hasUnsavedChanges()) {
            Toast.makeText(this, "白名单没有变化", Toast.LENGTH_SHORT).show();
            return;
        }
        List<String> packages = new ArrayList<>();
        for (AppItem a : allApps) if (a.checked) packages.add(a.packageName);
        Collections.sort(packages);
        StringBuilder sb = new StringBuilder();
        for (String p : packages) sb.append(p).append('\n');
        final String payload = sb.toString();
        setBusy(true);
        executor.execute(() -> {
            RootResult r = runRoot(CTL + "ui-set-whitelist", payload);
            JSONObject j = extractJson(r.output);
            main.post(() -> {
                setBusy(false);
                if (j != null) applyStatus(j);
                if (r.code == 0 && j != null) {
                    baselineWhitelist.clear();
                    baselineWhitelist.addAll(packages);
                    dirty = false;
                    updateBottomBar();
                    Toast.makeText(this, "白名单已保存并应用（" + packages.size() + " 个应用）", Toast.LENGTH_SHORT).show();
                } else {
                    String msg = r.output == null ? "" : r.output.trim();
                    if (msg.length() > 180) msg = msg.substring(0, 180) + "…";
                    Toast.makeText(this, "保存失败：" + (msg.isEmpty() ? "退出码 " + r.code : msg), Toast.LENGTH_LONG).show();
                    updateBottomBar();
                }
            });
        });
    }

    private class AppAdapter extends BaseAdapter {
        private final List<AppItem> items = new ArrayList<>();

        void setItems(List<AppItem> next) {
            items.clear();
            items.addAll(next);
            notifyDataSetChanged();
        }

        List<AppItem> getItems() {
            return items;
        }

        @Override public int getCount() { return items.size(); }
        @Override public Object getItem(int position) { return items.get(position); }
        @Override public long getItemId(int position) { return items.get(position).packageName.hashCode(); }

        @Override
        public View getView(int position, View convertView, ViewGroup parent) {
            Holder h;
            if (convertView == null) {
                LinearLayout row = new LinearLayout(MainActivity.this);
                row.setOrientation(LinearLayout.HORIZONTAL);
                row.setGravity(Gravity.CENTER_VERTICAL);
                row.setPadding(dp(12), dp(9), dp(8), dp(9));

                ImageView icon = new ImageView(MainActivity.this);
                LinearLayout.LayoutParams iconLp = new LinearLayout.LayoutParams(dp(38), dp(38));
                iconLp.setMargins(0, 0, dp(10), 0);
                row.addView(icon, iconLp);

                LinearLayout textCol = new LinearLayout(MainActivity.this);
                textCol.setOrientation(LinearLayout.VERTICAL);
                TextView label = textView("", 15, TEXT, true);
                label.setSingleLine(true);
                TextView pkg = textView("", 10.5f, MUTED, false);
                pkg.setSingleLine(true);
                LinearLayout.LayoutParams pkgLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                pkgLp.topMargin = dp(3);
                textCol.addView(label);
                textCol.addView(pkg, pkgLp);
                row.addView(textCol, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

                CheckBox check = new CheckBox(MainActivity.this);
                check.setClickable(false);
                check.setFocusable(false);
                check.setButtonTintList(android.content.res.ColorStateList.valueOf(ACCENT));
                row.addView(check, new LinearLayout.LayoutParams(dp(42), dp(42)));
                row.setTag(new Holder(row, icon, label, pkg, check));
                convertView = row;
            }
            h = (Holder) convertView.getTag();
            AppItem item = items.get(position);
            h.icon.setImageDrawable(item.icon);
            h.label.setText(item.label);
            h.pkg.setText(item.packageName + (item.system ? "  ·  系统" : ""));
            h.check.setChecked(item.checked);
            h.row.setBackgroundColor(item.checked ? ROW_SELECTED : CARD_DARK);
            h.row.setOnClickListener(v -> onItemToggled(item));
            return convertView;
        }
    }

    private static class Holder {
        final LinearLayout row;
        final ImageView icon;
        final TextView label;
        final TextView pkg;
        final CheckBox check;
        Holder(LinearLayout row, ImageView icon, TextView label, TextView pkg, CheckBox check) {
            this.row = row; this.icon = icon; this.label = label; this.pkg = pkg; this.check = check;
        }
    }

    private static class AppItem {
        ApplicationInfo info;
        String label;
        String packageName;
        Drawable icon;
        boolean system;
        boolean checked;
    }

    private static class RouteInfo {
        String group;
        String selected;
        String exit;
        String exitId;
        String type;
        String region;
        int delay;
        boolean alive;
        boolean hasHistory;
    }

    private static class NodeInfo {
        String id;
        String provider;
        String name;
        String type;
        String region;
        int delay;
        boolean alive;
        boolean hasHistory;
    }

    private static class NodeSnapshot {
        RouteInfo main;
        RouteInfo auto;
        RouteInfo fast;
        RouteInfo failover;
        RouteInfo ai;
        List<NodeInfo> nodes;
        List<ProviderStat> providers;
    }

    private static class ProviderStat {
        String id;
        int count;
        int alive;
    }

    private static class AirportInfo {
        String id;
        String name;
    }

    private static class AirportCheck {
        final String kind;
        final String text;
        AirportCheck(String kind, String text) { this.kind = kind; this.text = text; }
    }

    private static class ModeCard {
        String mode;
        LinearLayout view;
        TextView title;
    }

    // ---------------------------------------------------------------------
    // Root command bridge
    // ---------------------------------------------------------------------

    private static class RootResult {
        final int code;
        final String output;
        RootResult(int code, String output) { this.code = code; this.output = output; }
    }

    private RootResult runRoot(String command, String stdin) {
        Process process = null;
        ByteArrayOutputStream buffer = new ByteArrayOutputStream();
        Thread reader = null;
        try {
            ProcessBuilder pb = new ProcessBuilder("su", "-c", command);
            pb.redirectErrorStream(true);
            process = pb.start();
            final InputStream in = process.getInputStream();
            reader = new Thread(() -> {
                byte[] buf = new byte[4096];
                try {
                    int n;
                    while ((n = in.read(buf)) != -1) buffer.write(buf, 0, n);
                } catch (Exception ignored) { }
            }, "tproxy-root-reader");
            reader.start();
            try (OutputStream os = process.getOutputStream()) {
                if (stdin != null) os.write(stdin.getBytes(StandardCharsets.UTF_8));
                os.flush();
            } catch (Exception ignored) { }
            boolean finished;
            try {
                finished = process.waitFor(240, TimeUnit.SECONDS);
            } catch (Exception e) {
                finished = false;
            }
            if (!finished) {
                process.destroyForcibly();
                try { reader.join(1000); } catch (Exception ignored) { }
                return new RootResult(-2, "命令执行超时");
            }
            try { reader.join(2000); } catch (Exception ignored) { }
            return new RootResult(process.exitValue(), new String(buffer.toByteArray(), StandardCharsets.UTF_8));
        } catch (Exception e) {
            String msg = e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage();
            return new RootResult(-1, "无法执行 su/ctl.sh: " + msg);
        } finally {
            if (process != null) process.destroy();
        }
    }

    private static JSONObject extractJson(String text) {
        if (text == null) return null;
        int start = text.indexOf('{');
        int end = text.lastIndexOf('}');
        if (start < 0 || end <= start) return null;
        try {
            return new JSONObject(text.substring(start, end + 1));
        } catch (Exception e) {
            return null;
        }
    }
}
