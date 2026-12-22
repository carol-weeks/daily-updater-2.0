// SPDX-License-Identifier: AGPL-3.0-or-later
package io.github.jhdrummer3.dailyupdater;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.os.Build;

import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.text.DateFormat;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Date;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The work itself: look at every repo on the chosen GitHub accounts, find the
 * newest release APK of each, and install the ones that are newer than the
 * app on this phone. It reads GitHub's normal web pages, so no login is needed.
 */
final class Updater {
    static final String PREFS = "daily-updater";
    static final String DEFAULT_OWNERS = "carol-weeks jhdrummer3";
    /** Never installed (taken down for good). */
    static final Set<String> NEVER = new HashSet<>(Arrays.asList(
            "open-road-trucker", "road-ready", "lifepulse-atlas", "com.carolweeks.lifepulse",
            "pet-pals", "com.carolweeks.petpals"));
    static final String CHANNEL = "updates";
    private static volatile boolean running;

    private Updater() { }

    static SharedPreferences prefs(Context c) { return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE); }

    static boolean isRunning() { return running; }

    private static void status(Context c, String s) { prefs(c).edit().putString("status", s).apply(); }

    static final class Rel {
        String repo, tag, apkUrl, apkName, pkg, versionName = "";
        long versionCode;
    }

    /** Every repo of an account that is its own (not a fork), from the account's web page. */
    static List<String> repos(String owner) throws IOException {
        List<String> out = new ArrayList<>();
        Pattern p = Pattern.compile("href=\"/" + Pattern.quote(owner) + "/([A-Za-z0-9._-]+)\"[^>]*itemprop=\"name codeRepository\"");
        for (int page = 1; page < 20; page++) {
            Net.Page w = Net.get("https://github.com/" + owner + "?tab=repositories&type=source&page=" + page);
            if (w.code >= 400) { if (page == 1) throw new IOException("GitHub account " + owner + " not found"); break; }
            Matcher m = p.matcher(w.body);
            int n = 0;
            while (m.find()) { out.add(owner + "/" + m.group(1)); n++; }
            if (n < 30) break;
        }
        return out;
    }

    /** The newest release APK of a repo, or null. Remembered until a new release comes. */
    static Rel release(Context c, String repo) throws IOException {
        Net.Page w = Net.get("https://github.com/" + repo + "/releases/latest");
        Matcher t = Pattern.compile("/releases/tag/([^/?#]+)").matcher(w.finalUrl);
        if (w.code >= 400 || !t.find()) return null;
        String tag = t.group(1);
        SharedPreferences sp = prefs(c);
        String key = "rel:" + repo;
        String[] old = sp.getString(key, "").split("\t", -1);
        Rel r = new Rel();
        r.repo = repo;
        r.tag = tag;
        if (old.length == 6 && old[0].equals(tag)) {
            if (old[1].isEmpty()) return null; // this release has no APK
            r.apkUrl = old[1]; r.apkName = old[2]; r.pkg = old[3];
            r.versionCode = Long.parseLong(old[4]); r.versionName = old[5];
            return r;
        }
        Net.Page list = Net.get("https://github.com/" + repo + "/releases/expanded_assets/" + tag);
        Matcher a = Pattern.compile("href=\"(/[^\"]+/releases/download/[^\"]+\\.apk)\"").matcher(list.body);
        if (!a.find()) { sp.edit().putString(key, tag + "\t\t\t\t0\t").apply(); return null; }
        r.apkUrl = "https://github.com" + a.group(1);
        r.apkName = r.apkUrl.substring(r.apkUrl.lastIndexOf('/') + 1);
        ApkPeek.Info info = ApkPeek.read(r.apkUrl);
        r.pkg = info.packageName;
        r.versionCode = info.versionCode;
        r.versionName = info.versionName;
        sp.edit().putString(key, tag + "\t" + r.apkUrl + "\t" + r.apkName + "\t" + r.pkg + "\t" + r.versionCode + "\t" + r.versionName).apply();
        return r;
    }

    /** What phone this is, worked out fresh on every check. */
    static String machine() {
        String abi = Build.SUPPORTED_ABIS.length > 0 ? Build.SUPPORTED_ABIS[0] : "unknown";
        String name = Build.MODEL.toLowerCase().startsWith(Build.MANUFACTURER.toLowerCase()) ? Build.MODEL : Build.MANUFACTURER + " " + Build.MODEL;
        return name + ", Android " + Build.VERSION.RELEASE + ", " + abi + " processor";
    }

    static long installedVersion(PackageManager pm, String pkg) {
        try {
            PackageInfo pi = pm.getPackageInfo(pkg, 0);
            return Build.VERSION.SDK_INT >= 28 ? pi.getLongVersionCode() : pi.versionCode;
        } catch (PackageManager.NameNotFoundException e) { return -1; }
    }

    static String label(PackageManager pm, String pkg, String fallback) {
        try { return pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString(); }
        catch (PackageManager.NameNotFoundException e) { return fallback; }
    }

    /** Runs one check. manual is true when the person pressed the button. */
    static void run(Context c, boolean manual) {
        synchronized (Updater.class) { if (running) return; running = true; }
        List<String> report = new ArrayList<>();
        List<String> problems = new ArrayList<>();
        int started = 0;
        try {
            SharedPreferences sp = prefs(c);
            sp.edit().putString("installs", "").apply();
            PackageManager pm = c.getPackageManager();
            boolean newApps = sp.getBoolean("newApps", true);
            String[] owners = sp.getString("owners", DEFAULT_OWNERS).trim().split("\\s+");

            // 1. Every repo, every newest release APK.
            Map<String, Rel> byPkg = new LinkedHashMap<>();
            for (String owner : owners) {
                if (owner.isEmpty()) continue;
                status(c, "Looking at the GitHub account " + owner + ".");
                List<String> rs;
                try { rs = repos(owner); } catch (IOException e) { problems.add("Could not read the GitHub account " + owner + ": " + e.getMessage()); continue; }
                int i = 0;
                for (String repo : rs) {
                    i++;
                    String name = repo.substring(repo.indexOf('/') + 1).toLowerCase();
                    if (NEVER.contains(name)) continue;
                    status(c, "Checking " + owner + ", repo " + i + " of " + rs.size() + ": " + name + ".");
                    try {
                        Rel r = release(c, repo);
                        if (r == null || NEVER.contains(r.pkg)) continue;
                        // The same app on two accounts: the higher version wins.
                        Rel had = byPkg.get(r.pkg);
                        if (had != null && had.versionCode >= r.versionCode) continue;
                        byPkg.put(r.pkg, r);
                    } catch (IOException e) { problems.add("Could not check " + repo + ": " + e.getMessage()); }
                }
            }

            // 2. Which ones are newer than what is on the phone.
            List<Rel> todo = new ArrayList<>();
            Rel self = null;
            for (Rel r : byPkg.values()) {
                long have = installedVersion(pm, r.pkg);
                if (have < 0 && !newApps) continue;
                if (have >= r.versionCode) continue;
                if (r.pkg.equals(c.getPackageName())) self = r; else todo.add(r);
            }
            if (self != null) todo.add(self); // updating itself last, since it restarts the app

            if (todo.isEmpty()) {
                report.add("Every app is up to date (" + byPkg.size() + " apps checked).");
            } else if (Build.VERSION.SDK_INT >= 26 && !pm.canRequestPackageInstalls()) {
                report.add(todo.size() + " updates are waiting, but Daily Updater is not allowed to install apps yet. Open Daily Updater and press Allow installing apps.");
                notifyOpen(c, todo.size() + " app updates are waiting", "Open Daily Updater to allow it to install apps.");
            } else {
                // 3. Download and hand each one to Android's installer.
                File dir = new File(c.getCacheDir(), "apk");
                dir.mkdirs();
                int n = 0;
                for (Rel r : todo) {
                    n++;
                    final String what = label(pm, r.pkg, r.apkName) + " " + r.versionName;
                    final int num = n, all = todo.size();
                    status(c, "Downloading " + num + " of " + all + ": " + what + ".");
                    File f = new File(dir, r.pkg + ".apk");
                    try {
                        Net.download(r.apkUrl, f, (done, total) -> status(c, "Downloading " + num + " of " + all + ": " + what + ", "
                                + (total > 0 ? (done * 100 / total) + " percent." : (done >> 20) + " MB.")));
                        install(c, f, r, what);
                        started++;
                    } catch (Exception e) {
                        problems.add("Could not update " + what + ": " + e.getMessage());
                    } finally { f.delete(); }
                }
                report.add(started + " of " + todo.size() + " updates were handed to Android to install. If Android asks, say Install or Update.");
            }
        } catch (Exception e) {
            problems.add("Daily Updater stopped: " + e);
        } finally {
            StringBuilder b = new StringBuilder();
            b.append("This phone: ").append(machine()).append(".\n");
            b.append("Last check: ").append(DateFormat.getDateTimeInstance(DateFormat.LONG, DateFormat.SHORT).format(new Date())).append(".\n");
            for (String s : report) b.append(s).append('\n');
            if (!problems.isEmpty()) {
                b.append("Problems:\n");
                for (String s : problems) b.append("- ").append(s).append('\n');
            }
            prefs(c).edit().putString("report", b.toString().trim()).putString("status", "").apply();
            running = false;
            if (!manual && !problems.isEmpty()) notifyOpen(c, "Daily Updater had a problem", problems.get(0));
        }
    }

    static void install(Context c, File apk, Rel r, String what) throws IOException {
        PackageInstaller pi = c.getPackageManager().getPackageInstaller();
        PackageInstaller.SessionParams p = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        p.setAppPackageName(r.pkg);
        p.setSize(apk.length());
        if (Build.VERSION.SDK_INT >= 31) p.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED);
        int id = pi.createSession(p);
        try (PackageInstaller.Session s = pi.openSession(id)) {
            try (InputStream in = new FileInputStream(apk); OutputStream out = s.openWrite("app.apk", 0, apk.length())) {
                byte[] buf = new byte[65536];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                s.fsync(out);
            }
            Intent done = new Intent(c, InstallReceiver.class).putExtra("what", what).putExtra("pkg", r.pkg);
            int flags = PendingIntent.FLAG_UPDATE_CURRENT | (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0);
            PendingIntent pend = PendingIntent.getBroadcast(c, id, done, flags);
            s.commit(pend.getIntentSender());
        }
    }

    static void channel(Context c) {
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationManager nm = c.getSystemService(NotificationManager.class);
            nm.createNotificationChannel(new NotificationChannel(CHANNEL, "App updates", NotificationManager.IMPORTANCE_DEFAULT));
        }
    }

    static Notification.Builder note(Context c) {
        channel(c);
        Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(c, CHANNEL) : new Notification.Builder(c);
        return b.setSmallIcon(android.R.drawable.stat_sys_download_done).setAutoCancel(true);
    }

    static void notifyOpen(Context c, String title, String text) {
        Intent open = new Intent(c, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        PendingIntent pi = PendingIntent.getActivity(c, 0, open, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        try {
            c.getSystemService(NotificationManager.class).notify(1, note(c).setContentTitle(title).setContentText(text)
                    .setStyle(new Notification.BigTextStyle().bigText(text)).setContentIntent(pi).build());
        } catch (SecurityException e) { /* notifications not allowed */ }
    }
}
