// SPDX-License-Identifier: AGPL-3.0-or-later
package io.github.jhdrummer3.dailyupdater;

import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;
import android.content.SharedPreferences;

/** The once-a-day check, run by Android when the phone has internet. */
public class UpdateJob extends JobService {
    static final int ID = 1;

    static void schedule(Context c) {
        SharedPreferences sp = Updater.prefs(c);
        JobScheduler js = c.getSystemService(JobScheduler.class);
        if (!sp.getBoolean("daily", true)) { js.cancel(ID); return; }
        JobInfo job = new JobInfo.Builder(ID, new ComponentName(c, UpdateJob.class))
                .setPeriodic(24L * 60 * 60 * 1000, 4L * 60 * 60 * 1000)
                .setRequiredNetworkType(sp.getBoolean("wifiOnly", true) ? JobInfo.NETWORK_TYPE_UNMETERED : JobInfo.NETWORK_TYPE_ANY)
                .setRequiresBatteryNotLow(true)
                .setPersisted(true)
                .build();
        js.schedule(job);
    }

    @Override
    public boolean onStartJob(JobParameters params) {
        new Thread(() -> {
            Updater.run(this, false);
            jobFinished(params, false);
        }).start();
        return true;
    }

    @Override
    public boolean onStopJob(JobParameters params) { return true; }
}
