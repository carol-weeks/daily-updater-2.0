// SPDX-License-Identifier: AGPL-3.0-or-later
package io.github.jhdrummer3.dailyupdater;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.Charset;
import java.util.zip.Inflater;

/**
 * Finds out which app an APK on the web is (its package name and version)
 * without downloading all of it. An APK is a zip file: this reads only the
 * zip's table of contents at the end and the small AndroidManifest.xml inside,
 * with HTTP range requests. Usually a few kilobytes instead of megabytes.
 */
final class ApkPeek {
    static final class Info {
        String packageName;
        long versionCode;
        String versionName = "";
    }

    private ApkPeek() { }

    /** The bytes from start to end (inclusive). */
    private static final class Part { byte[] data; long total; long from; }

    private static Part range(String url, long start, long end) throws IOException {
        HttpURLConnection c = Net.open(url);
        c.setRequestProperty("Range", "bytes=" + start + "-" + end);
        int code = c.getResponseCode();
        if (code != 206) { c.disconnect(); throw new IOException("the server does not allow partial downloads (" + code + ")"); }
        String cr = c.getHeaderField("Content-Range"); // bytes a-b/total
        Part p = new Part();
        if (cr == null || !cr.contains("/")) throw new IOException("no Content-Range");
        String[] ab = cr.substring(cr.indexOf(' ') + 1, cr.indexOf('/')).split("-");
        p.from = Long.parseLong(ab[0].trim());
        p.total = Long.parseLong(cr.substring(cr.indexOf('/') + 1).trim());
        try (InputStream in = c.getInputStream()) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[16384];
            int n;
            while ((n = in.read(buf)) > 0) {
                out.write(buf, 0, n);
                if (out.size() > 8 * 1024 * 1024) throw new IOException("too much data");
            }
            p.data = out.toByteArray();
        } finally { c.disconnect(); }
        return p;
    }

    private static int u16(byte[] b, int i) { return (b[i] & 0xff) | (b[i + 1] & 0xff) << 8; }
    private static long u32(byte[] b, int i) { return (u16(b, i) | (long) u16(b, i + 2) << 16) & 0xffffffffL; }

    static Info read(String url) throws IOException {
        // GitHub's file server does not allow "the last N bytes", so ask for
        // one byte first to learn the size, then read the end by position.
        long total = range(url, 0, 0).total;
        Part tail = range(url, Math.max(0, total - 65536), total - 1);
        byte[] t = tail.data;
        int eocd = -1;
        for (int i = t.length - 22; i >= 0; i--) {
            if (u32(t, i) == 0x06054b50L) { eocd = i; break; }
        }
        if (eocd < 0) throw new IOException("not a zip file");
        long cdSize = u32(t, eocd + 12), cdOffset = u32(t, eocd + 16);
        byte[] cd;
        if (cdOffset >= tail.from) {
            int off = (int) (cdOffset - tail.from);
            cd = new byte[(int) cdSize];
            System.arraycopy(t, off, cd, 0, (int) cdSize);
        } else {
            cd = range(url, cdOffset, cdOffset + cdSize - 1).data;
        }
        int i = 0;
        while (i + 46 <= cd.length && u32(cd, i) == 0x02014b50L) {
            int method = u16(cd, i + 10);
            long comp = u32(cd, i + 20), plain = u32(cd, i + 24);
            int nameLen = u16(cd, i + 28), extraLen = u16(cd, i + 30), commentLen = u16(cd, i + 32);
            long local = u32(cd, i + 42);
            String name = new String(cd, i + 46, nameLen, Charset.forName("UTF-8"));
            if (name.equals("AndroidManifest.xml")) {
                byte[] lh = range(url, local, local + 30 + nameLen + 1024 + comp).data;
                int start = 30 + u16(lh, 26) + u16(lh, 28);
                byte[] raw = new byte[(int) comp];
                System.arraycopy(lh, start, raw, 0, (int) comp);
                byte[] xml;
                if (method == 0) xml = raw;
                else {
                    Inflater inf = new Inflater(true);
                    inf.setInput(raw);
                    xml = new byte[(int) plain];
                    try { inf.inflate(xml); } catch (Exception e) { throw new IOException("cannot unpack the manifest"); }
                    inf.end();
                }
                return parseManifest(xml);
            }
            i += 46 + nameLen + extraLen + commentLen;
        }
        throw new IOException("no AndroidManifest.xml in the APK");
    }

    /** Reads package, versionCode and versionName from Android's binary XML. */
    static Info parseManifest(byte[] x) throws IOException {
        String[] strings = new String[0];
        long[] resIds = new long[0];
        int pos = u16(x, 2);
        while (pos + 8 <= x.length) {
            int type = u16(x, pos), header = u16(x, pos + 2);
            long size = u32(x, pos + 4);
            if (size < 8) break;
            if (type == 0x0001) {
                int count = (int) u32(x, pos + 8);
                boolean utf8 = (u32(x, pos + 16) & 0x100) != 0;
                int data = pos + (int) u32(x, pos + 20);
                strings = new String[count];
                for (int s = 0; s < count; s++) {
                    int o = data + (int) u32(x, pos + header + s * 4);
                    if (utf8) {
                        int n = x[o] & 0xff; o += (n & 0x80) != 0 ? 2 : 1;
                        int len = x[o] & 0xff;
                        if ((len & 0x80) != 0) { len = (len & 0x7f) << 8 | (x[o + 1] & 0xff); o += 2; } else o += 1;
                        strings[s] = new String(x, o, len, Charset.forName("UTF-8"));
                    } else {
                        int len = u16(x, o); o += 2;
                        if ((len & 0x8000) != 0) { len = (len & 0x7fff) << 16 | u16(x, o); o += 2; }
                        strings[s] = new String(x, o, len * 2, Charset.forName("UTF-16LE"));
                    }
                }
            } else if (type == 0x0180) {
                int n = (int) ((size - header) / 4);
                resIds = new long[n];
                for (int r = 0; r < n; r++) resIds[r] = u32(x, pos + header + r * 4);
            } else if (type == 0x0102) {
                long nameIdx = u32(x, pos + 20);
                if (nameIdx < strings.length && "manifest".equals(strings[(int) nameIdx])) {
                    int attrStart = u16(x, pos + 24), attrSize = u16(x, pos + 26), count = u16(x, pos + 28);
                    Info info = new Info();
                    for (int a = 0; a < count; a++) {
                        int at = pos + 16 + attrStart + a * attrSize;
                        int an = (int) u32(x, at + 4);
                        long rawv = u32(x, at + 8);
                        int dtype = x[at + 15] & 0xff;
                        long data = u32(x, at + 16);
                        String aname = an < strings.length ? strings[an] : "";
                        long id = an < resIds.length ? resIds[an] : 0;
                        if (aname.equals("package")) info.packageName = rawv < strings.length ? strings[(int) rawv] : null;
                        else if (aname.equals("versionCode") || id == 0x0101021bL) info.versionCode = dtype == 0x03 && rawv < strings.length ? Long.parseLong(strings[(int) rawv]) : data;
                        else if (aname.equals("versionName") || id == 0x0101021cL) { if (rawv < strings.length) info.versionName = strings[(int) rawv]; }
                    }
                    if (info.packageName == null) throw new IOException("no package name in the manifest");
                    return info;
                }
            }
            pos += size;
        }
        throw new IOException("no manifest element");
    }
}
