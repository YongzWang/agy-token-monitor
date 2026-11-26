// Antigravity Token Monitor - Native Windows HUD (System Tray + Floating Always-on-Top Mini Bar)
// Strict C# 5 syntax for zero-dependency compilation with built-in .NET Framework 4.x csc.exe.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace AgyTokenMonitor
{
    internal sealed class PanelConfig
    {
        public string mode = "auto";
        public int compactThresholdPx = 320;
    }

    internal sealed class MenubarConfig
    {
        public bool enabled = true;
        public bool showContext = true;
        public bool show5h = true;
        public bool showWeekly = false;
    }

    internal sealed class OverlayConfig
    {
        public bool enabled = false;
        public bool showContext = true;
        public bool show5h = true;
        public bool showWeekly = true;
        public double opacity = 0.92;
        public bool onlyWhenAntigravityActive = false;
        public double? x = null;
        public double? y = null;
    }

    internal sealed class ThresholdsConfig
    {
        public double contextWarn = 0.6;
        public double contextDanger = 0.85;
        public double quotaWarn = 0.5;
        public double quotaDanger = 0.2;
    }

    internal sealed class MonitorConfig
    {
        public int refreshIntervalMs = 10000;
        public PanelConfig panel = new PanelConfig();
        public MenubarConfig menubar = new MenubarConfig();
        public OverlayConfig overlay = new OverlayConfig();
        public ThresholdsConfig thresholds = new ThresholdsConfig();
    }

    internal sealed class QuotaBucket
    {
        public string Window;
        public string Label;
        public double Remaining;
        public DateTime? ResetTime;
    }

    internal sealed class QuotaGroup
    {
        public string Name;
        public List<QuotaBucket> Buckets = new List<QuotaBucket>();
    }

    internal sealed class MonitorSnapshot
    {
        public string Title = "";
        public string Model = "";
        public double Used = 0;
        public double Max = 0;
        public int Calls = 0;
        public List<QuotaGroup> Groups = new List<QuotaGroup>();
        public string Error = null;

        public double ContextFraction
        {
            get { return Max > 0 ? Math.Min(1.0, Used / Max) : 0.0; }
        }

        public QuotaBucket FindPrimaryBucket(string windowName)
        {
            string lowerModel = (Model ?? "").ToLowerInvariant();
            bool preferClaude = lowerModel.Contains("claude") || lowerModel.Contains("gpt");
            bool preferGemini = lowerModel.Contains("gemini");
            QuotaBucket fallback = null;

            for (int i = 0; i < Groups.Count; i++)
            {
                QuotaGroup g = Groups[i];
                QuotaBucket found = null;
                for (int j = 0; j < g.Buckets.Count; j++)
                {
                    if (g.Buckets[j].Window == windowName)
                    {
                        found = g.Buckets[j];
                        break;
                    }
                }
                if (found == null) continue;

                string gLower = (g.Name ?? "").ToLowerInvariant();
                if (preferClaude && (gLower.Contains("claude") || gLower.Contains("gpt"))) return found;
                if (preferGemini && gLower.Contains("gemini")) return found;
                if (fallback == null || found.Remaining < fallback.Remaining) fallback = found;
            }
            return fallback;
        }
    }

    internal static class FormatterUtil
    {
        public static string Tokens(double n)
        {
            if (n >= 1000000.0) return (n / 1000000.0).ToString("0.00", CultureInfo.InvariantCulture) + "M";
            if (n >= 1000.0) return (n / 1000.0).ToString("0.0", CultureInfo.InvariantCulture) + "k";
            return Math.Round(n).ToString("0", CultureInfo.InvariantCulture);
        }

        public static string Percent(double ratio)
        {
            double clamped = Math.Max(0.0, Math.Min(1.0, ratio));
            if (clamped > 0.0 && clamped < 0.1)
            {
                return (clamped * 100.0).ToString("0.0", CultureInfo.InvariantCulture) + "%";
            }
            return Math.Round(clamped * 100.0).ToString("0", CultureInfo.InvariantCulture) + "%";
        }

        public static DateTime? ParseIso(object raw)
        {
            string s = raw as string;
            if (string.IsNullOrEmpty(s)) return null;
            DateTime dt;
            if (DateTime.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out dt))
            {
                return dt.ToLocalTime();
            }
            return null;
        }

        public static string ShortResetTime(DateTime? dt)
        {
            if (!dt.HasValue) return "满额";
            if (dt.Value <= DateTime.Now) return "即将";
            return dt.Value.ToString("HH:mm", CultureInfo.InvariantCulture);
        }

        public static string FullResetTime(DateTime? dt)
        {
            if (!dt.HasValue) return "未使用 · 满额";
            if (dt.Value <= DateTime.Now) return "即将重置";
            DateTime now = DateTime.Now;
            if (dt.Value.Date == now.Date)
            {
                return dt.Value.ToString("HH:mm", CultureInfo.InvariantCulture) + " 重置";
            }
            return dt.Value.ToString("M/d HH:mm", CultureInfo.InvariantCulture) + " 重置";
        }
    }

    internal sealed class LanguageServerClient
    {
        private readonly string _appDir;
        private readonly JavaScriptSerializer _json;

        public LanguageServerClient()
        {
            string envDir = Environment.GetEnvironmentVariable("ANTIGRAVITY_APP_DATA_DIR");
            if (!string.IsNullOrEmpty(envDir))
            {
                _appDir = envDir;
            }
            else
            {
                string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                _appDir = Path.Combine(home, ".gemini", "antigravity");
            }
            _json = new JavaScriptSerializer();
            _json.MaxJsonLength = 32 * 1024 * 1024;
        }

        private bool ResolveEndpoint(out int port, out string csrf)
        {
            port = 0;
            csrf = null;

            string envAddr = Environment.GetEnvironmentVariable("ANTIGRAVITY_LS_ADDRESS");
            string envCsrf = Environment.GetEnvironmentVariable("ANTIGRAVITY_CSRF_TOKEN");
            if (!string.IsNullOrEmpty(envAddr) && !string.IsNullOrEmpty(envCsrf))
            {
                int colon = envAddr.LastIndexOf(':');
                if (colon > 0 && int.TryParse(envAddr.Substring(colon + 1), out port))
                {
                    csrf = envCsrf;
                    return true;
                }
            }

            string daemonDir = Path.Combine(_appDir, "daemon");
            if (!Directory.Exists(daemonDir)) return false;

            FileInfo[] files = new DirectoryInfo(daemonDir).GetFiles("hub_*.json");
            Array.Sort(files, delegate(FileInfo a, FileInfo b) { return b.LastWriteTimeUtc.CompareTo(a.LastWriteTimeUtc); });

            for (int i = 0; i < files.Length; i++)
            {
                try
                {
                    string text = File.ReadAllText(files[i].FullName, Encoding.UTF8);
                    Dictionary<string, object> obj = _json.Deserialize<Dictionary<string, object>>(text);
                    if (obj != null && obj.ContainsKey("httpPort") && obj.ContainsKey("csrfToken"))
                    {
                        port = Convert.ToInt32(obj["httpPort"]);
                        csrf = Convert.ToString(obj["csrfToken"]);
                        if (port > 0 && !string.IsNullOrEmpty(csrf)) return true;
                    }
                }
                catch { }
            }
            return false;
        }

        private Dictionary<string, object> CallRpc(string method, string bodyJson, int port, string csrf)
        {
            string url = "http://127.0.0.1:" + port + "/exa.language_server_pb.LanguageServerService/" + method;
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
            req.Method = "POST";
            req.ContentType = "application/json";
            req.Headers["x-codeium-csrf-token"] = csrf;
            req.Timeout = 10000;
            req.ReadWriteTimeout = 10000;

            byte[] data = Encoding.UTF8.GetBytes(bodyJson);
            req.ContentLength = data.Length;
            using (Stream reqStream = req.GetRequestStream())
            {
                reqStream.Write(data, 0, data.Length);
            }

            using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
            using (StreamReader reader = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
            {
                string text = reader.ReadToEnd();
                return _json.Deserialize<Dictionary<string, object>>(text);
            }
        }

        public MonitorSnapshot FetchSnapshot()
        {
            MonitorSnapshot snap = new MonitorSnapshot();
            try
            {
                int port;
                string csrf;
                if (!ResolveEndpoint(out port, out csrf))
                {
                    snap.Title = "未连接";
                    snap.Error = "未找到运行中的 Antigravity 服务";
                    return snap;
                }

                Dictionary<string, object> quotaRaw = CallRpc("RetrieveUserQuotaSummary", "{}", port, csrf);
                snap.Groups = ParseQuota(quotaRaw);

                Dictionary<string, object> convRaw = CallRpc("GetAllCascadeTrajectories", "{}", port, csrf);
                string targetId;
                string targetTitle;
                if (PickActiveConversation(convRaw, out targetId, out targetTitle))
                {
                    snap.Title = targetTitle;
                    string payload = _json.Serialize(new Dictionary<string, object> { { "cascadeId", targetId } });
                    Dictionary<string, object> metaRaw = CallRpc("GetCascadeTrajectoryGeneratorMetadata", payload, port, csrf);
                    ParseContext(metaRaw, snap);
                }
                else
                {
                    snap.Title = "无活跃对话";
                }
            }
            catch (Exception ex)
            {
                snap.Title = "未连接";
                snap.Error = ex.Message;
            }
            return snap;
        }

        private static double ToDouble(object v)
        {
            if (v == null) return 0.0;
            try { return Convert.ToDouble(v, CultureInfo.InvariantCulture); }
            catch { return 0.0; }
        }

        private static List<QuotaGroup> ParseQuota(Dictionary<string, object> raw)
        {
            List<QuotaGroup> result = new List<QuotaGroup>();
            if (raw == null || !raw.ContainsKey("response")) return result;
            Dictionary<string, object> resp = raw["response"] as Dictionary<string, object>;
            if (resp == null || !resp.ContainsKey("groups")) return result;
            object[] groups = resp["groups"] as object[];
            if (groups == null) return result;

            for (int i = 0; i < groups.Length; i++)
            {
                Dictionary<string, object> g = groups[i] as Dictionary<string, object>;
                if (g == null) continue;
                QuotaGroup qg = new QuotaGroup();
                qg.Name = g.ContainsKey("displayName") ? Convert.ToString(g["displayName"]) : "Models";
                object[] buckets = g.ContainsKey("buckets") ? g["buckets"] as object[] : null;
                if (buckets != null)
                {
                    for (int j = 0; j < buckets.Length; j++)
                    {
                        Dictionary<string, object> b = buckets[j] as Dictionary<string, object>;
                        if (b == null) continue;
                        QuotaBucket qb = new QuotaBucket();
                        qb.Window = b.ContainsKey("window") ? Convert.ToString(b["window"]) : "";
                        qb.Label = b.ContainsKey("displayName") ? Convert.ToString(b["displayName"]) : qb.Window;
                        qb.Remaining = b.ContainsKey("remainingFraction") ? ToDouble(b["remainingFraction"]) : 1.0;
                        qb.ResetTime = b.ContainsKey("resetTime") ? FormatterUtil.ParseIso(b["resetTime"]) : null;
                        qg.Buckets.Add(qb);
                    }
                }
                result.Add(qg);
            }
            return result;
        }

        private static bool PickActiveConversation(Dictionary<string, object> raw, out string id, out string title)
        {
            id = null;
            title = null;
            if (raw == null || !raw.ContainsKey("trajectorySummaries")) return false;
            Dictionary<string, object> summaries = raw["trajectorySummaries"] as Dictionary<string, object>;
            if (summaries == null) return false;

            string bestId = null, bestTitle = null, bestMod = "";
            string runId = null, runTitle = null, runMod = "";

            foreach (KeyValuePair<string, object> kv in summaries)
            {
                Dictionary<string, object> s = kv.Value as Dictionary<string, object>;
                if (s == null) continue;
                if (s.ContainsKey("trajectoryType"))
                {
                    string t = Convert.ToString(s["trajectoryType"]);
                    if (!string.IsNullOrEmpty(t) && t != "CORTEX_TRAJECTORY_TYPE_CASCADE") continue;
                }
                string mod = s.ContainsKey("lastModifiedTime") ? Convert.ToString(s["lastModifiedTime"]) : "";
                string status = s.ContainsKey("status") ? Convert.ToString(s["status"]) : "";
                string name = null;
                if (s.ContainsKey("annotations"))
                {
                    Dictionary<string, object> ann = s["annotations"] as Dictionary<string, object>;
                    if (ann != null && ann.ContainsKey("title")) name = Convert.ToString(ann["title"]);
                }
                if (string.IsNullOrEmpty(name) && s.ContainsKey("summary")) name = Convert.ToString(s["summary"]);
                if (string.IsNullOrEmpty(name)) name = kv.Key.Length > 8 ? kv.Key.Substring(0, 8) : kv.Key;

                if (status.Contains("RUNNING") && string.CompareOrdinal(mod, runMod) > 0)
                {
                    runId = kv.Key;
                    runTitle = name;
                    runMod = mod;
                }
                if (string.CompareOrdinal(mod, bestMod) > 0)
                {
                    bestId = kv.Key;
                    bestTitle = name;
                    bestMod = mod;
                }
            }

            if (runId != null) { id = runId; title = runTitle; return true; }
            if (bestId != null) { id = bestId; title = bestTitle; return true; }
            return false;
        }

        private static void ParseContext(Dictionary<string, object> raw, MonitorSnapshot snap)
        {
            if (raw == null || !raw.ContainsKey("generatorMetadata")) return;
            object[] gens = raw["generatorMetadata"] as object[];
            if (gens == null) return;

            double estimated = 0, maxCtx = 0, lastTotal = 0;
            int calls = 0;
            string model = "";

            for (int i = 0; i < gens.Length; i++)
            {
                Dictionary<string, object> g = gens[i] as Dictionary<string, object>;
                if (g == null || !g.ContainsKey("chatModel")) continue;
                Dictionary<string, object> cm = g["chatModel"] as Dictionary<string, object>;
                if (cm == null) continue;

                if (cm.ContainsKey("modelDisplayName")) model = Convert.ToString(cm["modelDisplayName"]);
                if (cm.ContainsKey("chatStartMetadata"))
                {
                    Dictionary<string, object> start = cm["chatStartMetadata"] as Dictionary<string, object>;
                    if (start != null && start.ContainsKey("contextWindowMetadata"))
                    {
                        Dictionary<string, object> cw = start["contextWindowMetadata"] as Dictionary<string, object>;
                        if (cw != null)
                        {
                            if (cw.ContainsKey("estimatedTokensUsed")) estimated = ToDouble(cw["estimatedTokensUsed"]);
                            if (cw.ContainsKey("maxContextTokens")) maxCtx = ToDouble(cw["maxContextTokens"]);
                        }
                    }
                }
                if (cm.ContainsKey("usage"))
                {
                    Dictionary<string, object> u = cm["usage"] as Dictionary<string, object>;
                    if (u != null)
                    {
                        calls++;
                        double inp = u.ContainsKey("inputTokens") ? ToDouble(u["inputTokens"]) : 0;
                        double outp = u.ContainsKey("outputTokens") ? ToDouble(u["outputTokens"]) : 0;
                        double cr = u.ContainsKey("cacheReadTokens") ? ToDouble(u["cacheReadTokens"]) : 0;
                        double cw = u.ContainsKey("cacheWriteTokens") ? ToDouble(u["cacheWriteTokens"])
                                  : (u.ContainsKey("cacheCreationTokens") ? ToDouble(u["cacheCreationTokens"]) : 0);
                        lastTotal = inp + cr + cw + outp;
                    }
                }
            }

            snap.Used = Math.Max(estimated, lastTotal);
            snap.Max = maxCtx;
            snap.Model = model;
            snap.Calls = calls;
        }
    }

    internal sealed class FloatingOverlayForm : Form
    {
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int WS_EX_NOACTIVATE = 0x08000000;
        private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
        private const int DWMWCP_ROUND = 2;

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        private MonitorSnapshot _snapshot = new MonitorSnapshot();
        private OverlayConfig _overlay = new OverlayConfig();
        private ThresholdsConfig _thresholds = new ThresholdsConfig();
        private bool _dragging = false;
        private Point _dragStart;
        private readonly ToolTip _tooltip = new ToolTip();

        public event Action<int, int> PositionCommitted;

        public FloatingOverlayForm()
        {
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            TopMost = true;
            ShowInTaskbar = false;
            DoubleBuffered = true;
            BackColor = Color.FromArgb(28, 30, 36);
            Size = new Size(392, 34);
            Font = new Font("Segoe UI", 9f, FontStyle.Bold);
        }

        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
                return cp;
            }
        }

        protected override bool ShowWithoutActivation
        {
            get { return true; }
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try
            {
                int pref = DWMWCP_ROUND;
                DwmSetWindowAttribute(Handle, DWMWA_WINDOW_CORNER_PREFERENCE, ref pref, sizeof(int));
            }
            catch { }
        }

        public void UpdateData(MonitorSnapshot snapshot, OverlayConfig overlay, ThresholdsConfig thresholds)
        {
            _snapshot = snapshot;
            _overlay = overlay;
            _thresholds = thresholds;
            Opacity = Math.Max(0.4, Math.Min(1.0, overlay.opacity));

            bool sCtx = overlay.showContext || (!overlay.show5h && !overlay.showWeekly);
            int width = 26;
            if (sCtx) width += 102;
            if (sCtx && (overlay.show5h || overlay.showWeekly)) width += 10;
            if (overlay.show5h) width += 138;
            if (overlay.show5h && overlay.showWeekly) width += 10;
            if (overlay.showWeekly) width += 96;
            width = Math.Max(140, width);
            if (Width != width) Width = width;

            QuotaBucket wk = snapshot.FindPrimaryBucket("weekly");
            string wkTip = wk != null ? ("\n每周剩余: " + FormatterUtil.Percent(wk.Remaining) + " (" + FormatterUtil.FullResetTime(wk.ResetTime) + ")") : "";
            _tooltip.SetToolTip(this, snapshot.Title + "\n上下文: " + FormatterUtil.Tokens(snapshot.Used) + " / " + FormatterUtil.Tokens(snapshot.Max) + wkTip);
            Invalidate();
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.Button == MouseButtons.Left)
            {
                _dragging = true;
                _dragStart = e.Location;
            }
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (_dragging)
            {
                Location = new Point(Left + e.X - _dragStart.X, Top + e.Y - _dragStart.Y);
            }
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            if (_dragging && e.Button == MouseButtons.Left)
            {
                _dragging = false;
                if (PositionCommitted != null) PositionCommitted(Left, Top);
            }
        }

        private static Color ColorForContext(double frac, ThresholdsConfig t)
        {
            if (frac >= t.contextDanger) return Color.FromArgb(239, 68, 68);
            if (frac >= t.contextWarn) return Color.FromArgb(245, 158, 11);
            return Color.FromArgb(16, 185, 129);
        }

        private static Color ColorForQuota(double rem, ThresholdsConfig t)
        {
            if (rem <= t.quotaDanger) return Color.FromArgb(239, 68, 68);
            if (rem <= t.quotaWarn) return Color.FromArgb(245, 158, 11);
            return Color.FromArgb(16, 185, 129);
        }

        private static void DrawBar(Graphics g, int x, int y, int w, int h, double progress, Color fill)
        {
            using (SolidBrush bg = new SolidBrush(Color.FromArgb(62, 66, 76)))
            using (SolidBrush fg = new SolidBrush(fill))
            {
                g.FillRectangle(bg, x, y, w, h);
                int fw = (int)Math.Round(w * Math.Max(0.0, Math.Min(1.0, progress)));
                if (fw > 0) g.FillRectangle(fg, x, y, Math.Max(2, fw), h);
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(BackColor);

            using (Pen border = new Pen(Color.FromArgb(68, 72, 84), 1f))
            {
                g.DrawRectangle(border, 0, 0, Width - 1, Height - 1);
            }

            Color cColor = Color.Gray;
            Color q5Color = Color.FromArgb(16, 185, 129);
            Color wkColor = Color.FromArgb(16, 185, 129);
            Color dotColor = Color.Gray;

            QuotaBucket b5 = _snapshot.FindPrimaryBucket("5h");
            QuotaBucket bWk = _snapshot.FindPrimaryBucket("weekly");

            if (_snapshot.Error == null)
            {
                cColor = ColorForContext(_snapshot.ContextFraction, _thresholds);
                if (b5 != null) q5Color = ColorForQuota(b5.Remaining, _thresholds);
                if (bWk != null) wkColor = ColorForQuota(bWk.Remaining, _thresholds);

                Color red = Color.FromArgb(239, 68, 68);
                Color amber = Color.FromArgb(245, 158, 11);
                if (cColor == red || q5Color == red || wkColor == red) dotColor = red;
                else if (cColor == amber || q5Color == amber || wkColor == amber) dotColor = amber;
                else dotColor = Color.FromArgb(16, 185, 129);
            }

            int x = 10;
            using (SolidBrush dotBrush = new SolidBrush(dotColor))
            {
                g.FillEllipse(dotBrush, x, 13, 8, 8);
            }
            x += 14;

            bool sCtx = _overlay.showContext || (!_overlay.show5h && !_overlay.showWeekly);
            using (SolidBrush fg = new SolidBrush(Color.FromArgb(236, 238, 242)))
            using (SolidBrush muted = new SolidBrush(Color.FromArgb(156, 163, 175)))
            using (SolidBrush div = new SolidBrush(Color.FromArgb(68, 72, 84)))
            using (Font subFont = new Font("Segoe UI", 8f, FontStyle.Regular))
            {
                if (sCtx)
                {
                    string txt = _snapshot.Error != null ? "未连接" : ("Ctx " + FormatterUtil.Percent(_snapshot.ContextFraction));
                    g.DrawString(txt, Font, fg, x, 9);
                    x += 60;
                    DrawBar(g, x, 14, 34, 6, _snapshot.Error != null ? 0 : _snapshot.ContextFraction, cColor);
                    x += 42;
                }

                if (sCtx && (_overlay.show5h || _overlay.showWeekly))
                {
                    g.FillRectangle(div, x, 9, 1, 16);
                    x += 9;
                }

                if (_overlay.show5h)
                {
                    string txt = (_snapshot.Error != null || b5 == null) ? "5h --" : ("5h " + FormatterUtil.Percent(b5.Remaining));
                    g.DrawString(txt, Font, fg, x, 9);
                    x += 54;
                    DrawBar(g, x, 14, 34, 6, (_snapshot.Error != null || b5 == null) ? 0 : b5.Remaining, q5Color);
                    x += 38;
                    if (_snapshot.Error == null && b5 != null)
                    {
                        g.DrawString(FormatterUtil.ShortResetTime(b5.ResetTime), subFont, muted, x, 10);
                    }
                    x += 46;
                }

                if (_overlay.show5h && _overlay.showWeekly)
                {
                    g.FillRectangle(div, x, 9, 1, 16);
                    x += 9;
                }

                if (_overlay.showWeekly)
                {
                    string txt = (_snapshot.Error != null || bWk == null) ? "周 --" : ("周 " + FormatterUtil.Percent(bWk.Remaining));
                    g.DrawString(txt, Font, fg, x, 9);
                    x += 52;
                    DrawBar(g, x, 14, 34, 6, (_snapshot.Error != null || bWk == null) ? 0 : bWk.Remaining, wkColor);
                }
            }
        }
    }

    internal sealed class HudApplicationContext : ApplicationContext
    {
        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        private static extern bool DestroyIcon(IntPtr handle);

        private readonly string _dataDir;
        private readonly string _configPath;
        private readonly string _pidPath;
        private readonly LanguageServerClient _client = new LanguageServerClient();
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer();
        private readonly SynchronizationContext _ui;

        private MonitorConfig _config = new MonitorConfig();
        private MonitorSnapshot _lastSnapshot = new MonitorSnapshot();
        private NotifyIcon _trayIcon;
        private FloatingOverlayForm _overlayForm;
        private System.Windows.Forms.Timer _pollTimer;
        private System.Windows.Forms.Timer _focusTimer;
        private FileSystemWatcher _watcher;
        private Icon _currentIcon;

        public HudApplicationContext(string dataDir)
        {
            _dataDir = dataDir;
            _configPath = Path.Combine(dataDir, "config.json");
            _pidPath = Path.Combine(dataDir, "hud.pid");
            _ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();

            Directory.CreateDirectory(_dataDir);
            File.WriteAllText(_pidPath, Process.GetCurrentProcess().Id.ToString(CultureInfo.InvariantCulture));

            SetupWatcher();
            ReloadConfig();

            _pollTimer = new System.Windows.Forms.Timer();
            _pollTimer.Interval = Math.Max(3000, _config.refreshIntervalMs);
            _pollTimer.Tick += delegate { RefreshAsync(); };
            _pollTimer.Start();

            _focusTimer = new System.Windows.Forms.Timer();
            _focusTimer.Interval = 600;
            _focusTimer.Tick += delegate { ApplyOverlayVisibility(); };
            _focusTimer.Start();

            RefreshAsync();
        }

        private void SetupWatcher()
        {
            try
            {
                _watcher = new FileSystemWatcher(_dataDir, "config.json");
                _watcher.NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size;
                FileSystemEventHandler handler = delegate
                {
                    _ui.Post(delegate { ReloadConfig(); RefreshAsync(); }, null);
                };
                _watcher.Changed += handler;
                _watcher.Created += handler;
                _watcher.Renamed += delegate { _ui.Post(delegate { ReloadConfig(); RefreshAsync(); }, null); };
                _watcher.EnableRaisingEvents = true;
            }
            catch { }
        }

        private void ReloadConfig()
        {
            try
            {
                if (File.Exists(_configPath))
                {
                    string text = File.ReadAllText(_configPath, Encoding.UTF8);
                    MonitorConfig decoded = _json.Deserialize<MonitorConfig>(text);
                    if (decoded != null)
                    {
                        if (decoded.panel == null) decoded.panel = new PanelConfig();
                        if (decoded.menubar == null) decoded.menubar = new MenubarConfig();
                        if (decoded.overlay == null) decoded.overlay = new OverlayConfig();
                        if (decoded.thresholds == null) decoded.thresholds = new ThresholdsConfig();
                        _config = decoded;
                    }
                }
            }
            catch { }

            if (!_config.menubar.enabled && !_config.overlay.enabled)
            {
                ExitThread();
                return;
            }

            if (_pollTimer != null)
            {
                _pollTimer.Interval = Math.Max(3000, _config.refreshIntervalMs);
            }

            ApplyTrayState();
            ApplyOverlayState();
            Render();
        }

        private void PersistConfig()
        {
            try
            {
                string tmp = _configPath + ".tmp." + Process.GetCurrentProcess().Id;
                File.WriteAllText(tmp, _json.Serialize(_config), Encoding.UTF8);
                if (File.Exists(_configPath)) File.Delete(_configPath);
                File.Move(tmp, _configPath);
            }
            catch { }
        }

        private void ApplyTrayState()
        {
            if (_config.menubar.enabled)
            {
                if (_trayIcon == null)
                {
                    _trayIcon = new NotifyIcon();
                    _trayIcon.Visible = true;
                    _trayIcon.ContextMenuStrip = BuildMenu();
                }
            }
            else if (_trayIcon != null)
            {
                _trayIcon.Visible = false;
                _trayIcon.Dispose();
                _trayIcon = null;
            }
        }

        private void ApplyOverlayState()
        {
            if (_config.overlay.enabled)
            {
                if (_overlayForm == null)
                {
                    _overlayForm = new FloatingOverlayForm();
                    _overlayForm.ContextMenuStrip = BuildMenu();
                    _overlayForm.PositionCommitted += delegate(int x, int y)
                    {
                        _config.overlay.x = x;
                        _config.overlay.y = y;
                        PersistConfig();
                    };
                    if (_config.overlay.x.HasValue && _config.overlay.y.HasValue)
                    {
                        _overlayForm.Location = new Point((int)_config.overlay.x.Value, (int)_config.overlay.y.Value);
                    }
                    else
                    {
                        Rectangle work = Screen.PrimaryScreen.WorkingArea;
                        _overlayForm.Location = new Point(work.Right - 410, work.Bottom - 50);
                    }
                }
                ApplyOverlayVisibility();
            }
            else if (_overlayForm != null)
            {
                _overlayForm.Close();
                _overlayForm.Dispose();
                _overlayForm = null;
            }
        }

        private bool IsAntigravityActive()
        {
            try
            {
                IntPtr hwnd = GetForegroundWindow();
                if (hwnd == IntPtr.Zero) return false;
                uint pid;
                GetWindowThreadProcessId(hwnd, out pid);
                if (pid == (uint)Process.GetCurrentProcess().Id) return true;
                using (Process p = Process.GetProcessById((int)pid))
                {
                    return p.ProcessName.ToLowerInvariant().Contains("antigravity");
                }
            }
            catch { return false; }
        }

        private void ApplyOverlayVisibility()
        {
            if (_overlayForm == null || !_config.overlay.enabled) return;
            bool shouldShow = !_config.overlay.onlyWhenAntigravityActive || IsAntigravityActive();
            if (shouldShow && !_overlayForm.Visible) _overlayForm.Show();
            else if (!shouldShow && _overlayForm.Visible) _overlayForm.Hide();
        }

        private void RefreshAsync()
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                MonitorSnapshot snap = _client.FetchSnapshot();
                _ui.Post(delegate
                {
                    _lastSnapshot = snap;
                    Render();
                }, null);
            });
        }

        private void Render()
        {
            if (_trayIcon != null)
            {
                UpdateTrayIcon(_lastSnapshot);
                _trayIcon.ContextMenuStrip = BuildMenu();
            }
            if (_overlayForm != null)
            {
                _overlayForm.UpdateData(_lastSnapshot, _config.overlay, _config.thresholds);
                _overlayForm.ContextMenuStrip = BuildMenu();
            }
        }

        private void UpdateTrayIcon(MonitorSnapshot snap)
        {
            Color dot = Color.FromArgb(16, 185, 129);
            string tip;
            if (snap.Error != null)
            {
                dot = Color.Gray;
                tip = "Antigravity Token 监视器 (未连接)";
            }
            else
            {
                double cFrac = snap.ContextFraction;
                QuotaBucket b5 = snap.FindPrimaryBucket("5h");
                QuotaBucket bWk = snap.FindPrimaryBucket("weekly");

                if (cFrac >= _config.thresholds.contextDanger || (b5 != null && b5.Remaining <= _config.thresholds.quotaDanger))
                    dot = Color.FromArgb(239, 68, 68);
                else if (cFrac >= _config.thresholds.contextWarn || (b5 != null && b5.Remaining <= _config.thresholds.quotaWarn))
                    dot = Color.FromArgb(245, 158, 11);

                List<string> parts = new List<string>();
                if (_config.menubar.showContext) parts.Add("Ctx " + FormatterUtil.Percent(cFrac));
                if (_config.menubar.show5h && b5 != null) parts.Add("5h " + FormatterUtil.Percent(b5.Remaining));
                if (_config.menubar.showWeekly && bWk != null) parts.Add("周 " + FormatterUtil.Percent(bWk.Remaining));
                tip = parts.Count > 0 ? string.Join(" · ", parts.ToArray()) : "AGY Token Monitor";
            }

            if (tip.Length > 63) tip = tip.Substring(0, 63);
            _trayIcon.Text = tip;

            using (Bitmap bmp = new Bitmap(16, 16))
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);
                using (SolidBrush br = new SolidBrush(dot))
                {
                    g.FillEllipse(br, 2, 2, 12, 12);
                }
                IntPtr hIcon = bmp.GetHicon();
                Icon next = (Icon)Icon.FromHandle(hIcon).Clone();
                DestroyIcon(hIcon);
                _trayIcon.Icon = next;
                if (_currentIcon != null) _currentIcon.Dispose();
                _currentIcon = next;
            }
        }

        private ContextMenuStrip BuildMenu()
        {
            ContextMenuStrip menu = new ContextMenuStrip();
            if (_lastSnapshot.Error != null)
            {
                ToolStripMenuItem err = new ToolStripMenuItem("状态: " + _lastSnapshot.Error);
                err.Enabled = false;
                menu.Items.Add(err);
            }
            else
            {
                ToolStripMenuItem title = new ToolStripMenuItem("对话: " + _lastSnapshot.Title);
                title.Enabled = false;
                menu.Items.Add(title);

                ToolStripMenuItem ctx = new ToolStripMenuItem("上下文: " + FormatterUtil.Tokens(_lastSnapshot.Used) + " / " + FormatterUtil.Tokens(_lastSnapshot.Max) + " (" + FormatterUtil.Percent(_lastSnapshot.ContextFraction) + ")");
                ctx.Enabled = false;
                menu.Items.Add(ctx);

                if (!string.IsNullOrEmpty(_lastSnapshot.Model))
                {
                    ToolStripMenuItem model = new ToolStripMenuItem("模型: " + _lastSnapshot.Model + " · " + _lastSnapshot.Calls + " 次调用");
                    model.Enabled = false;
                    menu.Items.Add(model);
                }

                menu.Items.Add(new ToolStripSeparator());
                for (int i = 0; i < _lastSnapshot.Groups.Count; i++)
                {
                    QuotaGroup grp = _lastSnapshot.Groups[i];
                    ToolStripMenuItem gh = new ToolStripMenuItem(grp.Name);
                    gh.Enabled = false;
                    menu.Items.Add(gh);

                    for (int j = 0; j < grp.Buckets.Count; j++)
                    {
                        QuotaBucket b = grp.Buckets[j];
                        string wLabel = b.Window == "5h" ? "5 小时" : (b.Window == "weekly" ? "每周" : b.Label);
                        ToolStripMenuItem bi = new ToolStripMenuItem("  " + wLabel + ": 剩 " + FormatterUtil.Percent(b.Remaining) + " · " + FormatterUtil.FullResetTime(b.ResetTime));
                        bi.Enabled = false;
                        menu.Items.Add(bi);
                    }
                }
            }

            menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem toggleOv = new ToolStripMenuItem("显示置顶迷你悬浮条");
            toggleOv.Checked = _config.overlay.enabled;
            toggleOv.Click += delegate
            {
                _config.overlay.enabled = !_config.overlay.enabled;
                PersistConfig();
                ApplyOverlayState();
                Render();
            };
            menu.Items.Add(toggleOv);

            ToolStripMenuItem toggleActive = new ToolStripMenuItem("仅在 Antigravity 前台显示悬浮条");
            toggleActive.Checked = _config.overlay.onlyWhenAntigravityActive;
            toggleActive.Enabled = _config.overlay.enabled;
            toggleActive.Click += delegate
            {
                _config.overlay.onlyWhenAntigravityActive = !_config.overlay.onlyWhenAntigravityActive;
                PersistConfig();
                ApplyOverlayVisibility();
            };
            menu.Items.Add(toggleActive);

            ToolStripMenuItem refreshItem = new ToolStripMenuItem("立即刷新");
            refreshItem.Click += delegate { RefreshAsync(); };
            menu.Items.Add(refreshItem);

            menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem quitItem = new ToolStripMenuItem("退出常驻监视器");
            quitItem.Click += delegate { ExitThread(); };
            menu.Items.Add(quitItem);

            return menu;
        }

        protected override void ExitThreadCore()
        {
            if (_watcher != null) _watcher.Dispose();
            if (_pollTimer != null) _pollTimer.Dispose();
            if (_focusTimer != null) _focusTimer.Dispose();
            if (_overlayForm != null) { _overlayForm.Close(); _overlayForm.Dispose(); }
            if (_trayIcon != null) { _trayIcon.Visible = false; _trayIcon.Dispose(); }
            if (_currentIcon != null) _currentIcon.Dispose();
            try { if (File.Exists(_pidPath)) File.Delete(_pidPath); } catch { }
            base.ExitThreadCore();
        }
    }

    internal static class Program
    {
        private static string ResolveDataDir(string[] args)
        {
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--data-dir" && i + 1 < args.Length) return args[i + 1];
                if (args[i].StartsWith("--data-dir=", StringComparison.Ordinal)) return args[i].Substring("--data-dir=".Length);
            }
            string env = Environment.GetEnvironmentVariable("TOKEN_MONITOR_DATA_DIR");
            if (!string.IsNullOrEmpty(env)) return env;
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            return Path.Combine(home, ".gemini", "antigravity", "plugin_data", "agy-token-monitor");
        }

        [STAThread]
        public static void Main(string[] args)
        {
            bool createdNew;
            using (Mutex mutex = new Mutex(true, "Local\\AgyTokenMonitorHUD", out createdNew))
            {
                if (!createdNew) return;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new HudApplicationContext(ResolveDataDir(args)));
            }
        }
    }
}
