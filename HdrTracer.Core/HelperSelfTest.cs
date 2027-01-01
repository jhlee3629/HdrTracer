using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace HdrTracer.Core;

public static class HelperSelfTest
{
    public static int Run(string outFile, bool direct, string[] drives)
    {
        var lines = new List<string>();
        void Put(string k, object v) => lines.Add(k + "=" + v);
        try
        {
            var sw = Stopwatch.StartNew();
            using var client = HelperClient.TryConnect(5000);
            Put("connect", client is not null);
            Put("connect.ms", sw.ElapsedMilliseconds);
            if (client is null) return 1;

            Put("ping", client.Ping());

            foreach (var drive in drives)
            {
                string d = drive.Substring(0, 1).ToUpperInvariant();
                string dl = d + ":";
                try
                {
                    sw.Restart();
                    var (hix, hj, hu) = client.BuildIndex(dl);
                    Put(d + ".helper.ms", sw.ElapsedMilliseconds);
                    Put(d + ".helper.count", hix.Count);
                    Put(d + ".helper.live", hix.LiveCount);
                    Put(d + ".helper.files", hix.FileCount);
                    Put(d + ".helper.dirs", hix.DirCount);

                    var jq = client.QueryJournal(dl);
                    Put(d + ".journal.same", jq.JournalId == hj);
                    Put(d + ".journal.next", jq.NextUsn >= hu);

                    if (direct)
                    {
                        sw.Restart();
                        var (dix, dj, _) = RawMftReader.BuildIndexWithJournalInfo(dl);
                        Put(d + ".direct.ms", sw.ElapsedMilliseconds);
                        Put(d + ".direct.count", dix.Count);
                        Put(d + ".direct.live", dix.LiveCount);
                        Put(d + ".direct.files", dix.FileCount);
                        Put(d + ".direct.dirs", dix.DirCount);
                        Put(d + ".direct.journal.same", dj == hj);

                        var refs = new HashSet<ulong>();
                        var pairs = new HashSet<(ulong, string)>();
                        for (int i = 0; i < dix.Count; i++)
                        {
                            if (dix.IsDeleted(i)) continue;
                            refs.Add(dix.MftRefAt(i));
                            pairs.Add((dix.MftRefAt(i), dix.GetName(i)));
                        }
                        int compared = 0, missing = 0, differ = 0;
                        for (int i = 0; i < hix.Count; i++)
                        {
                            if (hix.IsDeleted(i)) continue;
                            compared++;
                            if (!refs.Contains(hix.MftRefAt(i))) missing++;
                            else if (!pairs.Contains((hix.MftRefAt(i), hix.GetName(i)))) differ++;
                        }
                        Put(d + ".compare.total", compared);
                        Put(d + ".compare.missing", missing);
                        Put(d + ".compare.differ", differ);

                        int metaSame = 0, metaDiff = 0, metaFail = 0, metaTried = 0;
                        int step = Math.Max(1, hix.Count / 400);
                        for (int i = 0; i < hix.Count && metaTried < 200; i += step)
                        {
                            if (hix.IsDeleted(i) || hix.IsDirectory(i)) continue;
                            metaTried++;
                            ulong r = hix.MftRefAt(i), pr = hix.ParentRefAt(i);
                            var name = hix.GetName(i);
                            bool a = client.RecordMeta(dl, r, pr, name, out long hs, out long ht);
                            bool b = MftRecordMeta.TryGet(dl, r, pr, name, out long ds, out long dt);
                            if (a && b && hs == ds && ht == dt) metaSame++;
                            else if (a != b || (a && (hs != ds || ht != dt))) metaDiff++;
                            else metaFail++;
                        }
                        Put(d + ".meta.tried", metaTried);
                        Put(d + ".meta.same", metaSame);
                        Put(d + ".meta.diff", metaDiff);
                        Put(d + ".meta.bothfail", metaFail);
                    }

                    string tempRoot = Path.GetPathRoot(Path.GetTempPath()) ?? "";
                    if (string.Equals(tempRoot.TrimEnd('\\'), dl, StringComparison.OrdinalIgnoreCase))
                    {
                        var before = client.QueryJournal(dl);
                        string fname = "hdrhelper_" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".txt";
                        string path = Path.Combine(Path.GetTempPath(), fname);
                        File.WriteAllText(path, "x");
                        File.Delete(path);
                        sw.Restart();
                        bool found = false;
                        long next = before.NextUsn;
                        var buf = new byte[1 << 16];
                        while (!found && sw.ElapsedMilliseconds < 5000)
                        {
                            int st = client.ReadJournal(dl, before.JournalId, next, 0xFFFFFFFF, false, buf, out int n);
                            if (st != 0) { Put(d + ".read.error", st); break; }
                            if (n >= 8)
                            {
                                next = BitConverter.ToInt64(buf, 0);
                                found = ContainsName(buf, n, fname);
                            }
                            if (!found) Thread.Sleep(100);
                        }
                        Put(d + ".read.found", found);
                        Put(d + ".read.ms", sw.ElapsedMilliseconds);
                    }
                }
                catch (Exception ex)
                {
                    Put(d + ".error", ex.GetType().Name + ": " + ex.Message.Replace('\n', ' '));
                }
            }
            return 0;
        }
        catch (Exception ex)
        {
            Put("error", ex.GetType().Name + ": " + ex.Message.Replace('\n', ' '));
            return 1;
        }
        finally
        {
            File.WriteAllLines(outFile, lines, new UTF8Encoding(false));
        }
    }

    private static bool ContainsName(byte[] buf, int n, string name)
    {
        int pos = 8;
        while (pos + 60 <= n)
        {
            int len = BitConverter.ToInt32(buf, pos);
            if (len <= 0 || pos + len > n) break;
            int nameLen = BitConverter.ToUInt16(buf, pos + 56);
            int nameOff = BitConverter.ToUInt16(buf, pos + 58);
            if (pos + nameOff + nameLen <= n)
            {
                var s = Encoding.Unicode.GetString(buf, pos + nameOff, nameLen);
                if (string.Equals(s, name, StringComparison.OrdinalIgnoreCase)) return true;
            }
            pos += len;
        }
        return false;
    }
}
