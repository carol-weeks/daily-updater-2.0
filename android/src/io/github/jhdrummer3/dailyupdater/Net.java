// SPDX-License-Identifier: AGPL-3.0-or-later
package io.github.jhdrummer3.dailyupdater;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;

/** Small helpers for reading GitHub's web pages and downloading files. */
final class Net {
    private Net() { }

    static HttpURLConnection open(String url) throws IOException {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setRequestProperty("User-Agent", "daily-updater-android");
        c.setConnectTimeout(30000);
        c.setReadTimeout(60000);
        c.setInstanceFollowRedirects(true);
        return c;
    }

    static final class Page { String body = ""; String finalUrl = ""; int code; }

    /** A web page as text, and the address it ended up at after redirects. */
    static Page get(String url) throws IOException {
        HttpURLConnection c = open(url);
        Page p = new Page();
        try {
            p.code = c.getResponseCode();
            p.finalUrl = c.getURL().toString();
            if (p.code >= 400) return p;
            try (InputStream in = c.getInputStream()) {
                ByteArrayOutputStream out = new ByteArrayOutputStream();
                byte[] buf = new byte[16384];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                p.body = out.toString("UTF-8");
            }
        } finally { c.disconnect(); }
        return p;
    }

    interface Progress { void at(long done, long total); }

    static void download(String url, File to, Progress progress) throws IOException {
        HttpURLConnection c = open(url);
        try {
            int code = c.getResponseCode();
            if (code != 200) throw new IOException("download failed (" + code + ")");
            long total = c.getContentLengthLong(), done = 0, last = 0;
            try (InputStream in = c.getInputStream(); OutputStream out = new FileOutputStream(to)) {
                byte[] buf = new byte[65536];
                int n;
                while ((n = in.read(buf)) > 0) {
                    out.write(buf, 0, n);
                    done += n;
                    if (progress != null && done - last > 4 * 1024 * 1024) { last = done; progress.at(done, total); }
                }
            }
        } finally { c.disconnect(); }
    }
}
