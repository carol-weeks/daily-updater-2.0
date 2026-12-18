// SPDX-License-Identifier: AGPL-3.0-or-later
package io.github.jhdrummer3.dailyupdater;

import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.text.InputType;
import android.util.TypedValue;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

/** The one screen: check now, settings, and the last report. Works with TalkBack. */
public class MainActivity extends Activity implements SharedPreferences.OnSharedPreferenceChangeListener {
    static volatile boolean visible;
    private TextView status, report;
    private Button checkNow, allow;
    private SharedPreferences sp;

    private int dp(int v) { return (int) TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()); }

    private TextView text(LinearLayout box, String s, float size) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, size);
        t.setPadding(0, dp(8), 0, dp(8));
        box.addView(t);
        return t;
    }

    private Button button(LinearLayout box, String s, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(s);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
        b.setMinHeight(dp(56));
        b.setOnClickListener(l);
        box.addView(b);
        return b;
    }

    private CheckBox check(LinearLayout box, String s, String key, boolean def) {
        CheckBox c = new CheckBox(this);
        c.setText(s);
        c.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
        c.setMinHeight(dp(56));
        c.setChecked(sp.getBoolean(key, def));
        c.setOnCheckedChangeListener((v, on) -> {
            sp.edit().putBoolean(key, on).apply();
            UpdateJob.schedule(this);
        });
        box.addView(c);
        return c;
    }

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        sp = Updater.prefs(this);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(dp(20), dp(16), dp(20), dp(24));

        TextView title = text(box, "Daily Updater", 26);
        if (Build.VERSION.SDK_INT >= 28) title.setAccessibilityHeading(true);
        text(box, "Once a day, Daily Updater installs the newest versions of your apps from the GitHub accounts below. It never removes an app.", 17);

        status = text(box, "", 18);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);

        checkNow = button(box, "Check and update now", v -> {
            if (Updater.isRunning()) return;
            status.setText("Starting.");
            new Thread(() -> Updater.run(getApplicationContext(), true)).start();
        });
        allow = button(box, "Allow installing apps", v -> startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + getPackageName()))));

        TextView h2 = text(box, "Settings", 22);
        if (Build.VERSION.SDK_INT >= 28) h2.setAccessibilityHeading(true);
        check(box, "Check every day", "daily", true);
        check(box, "Only on Wi-Fi", "wifiOnly", true);
        check(box, "Also install apps I don't have yet", "newApps", true);

        TextView ownersLabel = text(box, "GitHub accounts to follow, separated by spaces. The first one wins when two have the same app.", 17);
        EditText owners = new EditText(this);
        owners.setText(sp.getString("owners", Updater.DEFAULT_OWNERS));
        owners.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
        owners.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        owners.setImeOptions(EditorInfo.IME_ACTION_DONE);
        owners.setContentDescription("GitHub accounts to follow");
        owners.setId(View.generateViewId());
        ownersLabel.setLabelFor(owners.getId());
        box.addView(owners);
        button(box, "Save accounts", v -> {
            String s = owners.getText().toString().trim().replaceAll("\\s+", " ");
            sp.edit().putString("owners", s.isEmpty() ? Updater.DEFAULT_OWNERS : s).apply();
            if (s.isEmpty()) owners.setText(Updater.DEFAULT_OWNERS);
            status.setText("Saved.");
        });

        TextView h3 = text(box, "Last report", 22);
        if (Build.VERSION.SDK_INT >= 28) h3.setAccessibilityHeading(true);
        report = text(box, "", 17);
        report.setTextIsSelectable(true);

        ScrollView scroll = new ScrollView(this);
        scroll.addView(box);
        setContentView(scroll);

        Updater.channel(this);
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission("android.permission.POST_NOTIFICATIONS") != 0) {
            requestPermissions(new String[] { "android.permission.POST_NOTIFICATIONS" }, 1);
        }
        UpdateJob.schedule(this);
    }

    private void refresh() {
        String s = sp.getString("status", "");
        status.setText(s.isEmpty() ? (Updater.isRunning() ? "Working." : "Ready.") : s);
        checkNow.setEnabled(!Updater.isRunning());
        String r = sp.getString("report", "No check yet. Press Check and update now.");
        String inst = sp.getString("installs", "");
        report.setText(inst.isEmpty() ? r : r + "\n" + inst);
        boolean can = Build.VERSION.SDK_INT < 26 || getPackageManager().canRequestPackageInstalls();
        allow.setVisibility(can ? View.GONE : View.VISIBLE);
    }

    @Override
    public void onSharedPreferenceChanged(SharedPreferences p, String key) { runOnUiThread(this::refresh); }

    @Override
    protected void onResume() {
        super.onResume();
        visible = true;
        sp.registerOnSharedPreferenceChangeListener(this);
        refresh();
    }

    @Override
    protected void onPause() {
        visible = false;
        sp.unregisterOnSharedPreferenceChangeListener(this);
        super.onPause();
    }
}
