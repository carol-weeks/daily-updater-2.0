// SPDX-License-Identifier: AGPL-3.0-or-later
package io.github.jhdrummer3.dailyupdater;

import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageInstaller;

/** Hears back from Android's installer about each update. */
public class InstallReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context c, Intent i) {
        int status = i.getIntExtra(PackageInstaller.EXTRA_STATUS, -999);
        String what = i.getStringExtra("what");
        String pkg = i.getStringExtra("pkg");
        int id = pkg == null ? 2 : 1000 + (pkg.hashCode() & 0xffff);
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            // Android wants the person to say yes.
            Intent confirm = i.getParcelableExtra(Intent.EXTRA_INTENT);
            if (confirm == null) return;
            confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            if (MainActivity.visible) {
                try { c.startActivity(confirm); return; } catch (Exception e) { /* fall back to a notification */ }
            }
            PendingIntent pi = PendingIntent.getActivity(c, id, confirm, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
            try {
                nm.notify(id, Updater.note(c).setContentTitle("Update ready: " + what)
                        .setContentText("Tap to install it.").setContentIntent(pi).build());
            } catch (SecurityException e) { /* notifications not allowed */ }
            return;
        }
        nm.cancel(id);
        String line;
        if (status == PackageInstaller.STATUS_SUCCESS) line = "Updated " + what + ".";
        else if (status == PackageInstaller.STATUS_FAILURE_ABORTED) line = what + " was not installed this time. It will be offered again.";
        else if (status == PackageInstaller.STATUS_FAILURE_CONFLICT || status == PackageInstaller.STATUS_FAILURE_INCOMPATIBLE)
            line = what + " is signed differently from the copy on this phone, so it was skipped.";
        else if (status == PackageInstaller.STATUS_FAILURE_STORAGE) line = what + " did not fit: the phone is low on space.";
        else line = what + " did not install: " + i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
        SharedPreferences sp = Updater.prefs(c);
        sp.edit().putString("installs", (sp.getString("installs", "") + "\n" + line).trim()).apply();
    }
}
