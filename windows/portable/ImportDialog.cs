using System;
using System.Drawing;
using System.Threading.Tasks;
using System.Windows.Forms;

// First launch only, before starting Flutter or its health timer.
internal static class ImportDialog
{
    internal static bool Show(long bytes, long required, long available, string problem,
                              Action<Action<int>> import)
    {
        Application.EnableVisualStyles();
        using (var form = Create(bytes, required, available, problem, import))
            return form.ShowDialog() == DialogResult.OK;
    }

    static string Space(long bytes, bool roundUp)
    {
        if (bytes < 0) return "未知";
        const int unit = 1024 * 1024;
        long mib = bytes / unit + (roundUp && bytes % unit != 0 ? 1 : 0);
        return mib.ToString("N0") + " MiB";
    }

    static Label Line(string text)
    {
        return new Label {
            Text = text, AutoSize = true, UseMnemonic = false,
            MaximumSize = new Size(448, 0), Margin = new Padding(0, 0, 0, 12)
        };
    }

    internal static Form Create(long bytes, long required, long available, string problem,
                                Action<Action<int>> import)
    {
        var form = new Form {
            Text = "什锦铺 · Windows 便携版", StartPosition = FormStartPosition.CenterScreen,
            FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false,
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, BackColor = Color.White,
            Font = new Font("Microsoft YaHei UI", 10), ForeColor = Color.FromArgb(46, 42, 40)
        };
        form.SuspendLayout();
        form.AutoScaleDimensions = new SizeF(96, 96);
        form.AutoScaleMode = AutoScaleMode.Dpi;
        var body = new TableLayoutPanel {
            ColumnCount = 1, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Padding = new Padding(26, 22, 26, 20), Dock = DockStyle.Fill
        };
        var title = Line("要导入普通版的阅读数据吗？");
        title.Font = new Font(form.Font.FontFamily, 15, FontStyle.Bold);
        body.Controls.Add(title);
        body.Controls.Add(Line("请先退出普通版。导入会复制书架、进度、书签、划线、离线章节与配图，以及常用设置。普通版数据会保留。"));
        body.Controls.Add(Line("不导入账号、插件、本地图书文件和音视频。选择「全新开始」后将跳过导入并创建空书架。想稍后导入，请关闭此窗口。"));
        var summary = Line("数据量  " + Space(bytes, true) + "　　所需空间  " +
                           Space(required, true) + "　　可用空间  " + Space(available, false));
        summary.BackColor = Color.FromArgb(247, 245, 243);
        summary.Padding = new Padding(12);
        summary.MinimumSize = new Size(448, 0);
        body.Controls.Add(summary);
        var status = Line(problem ?? "");
        status.Visible = problem != null;
        status.ForeColor = Color.Firebrick;
        body.Controls.Add(status);
        var progress = new ProgressBar { Dock = DockStyle.Top, Height = 12, Visible = false };
        body.Controls.Add(progress);
        var actions = new FlowLayoutPanel {
            AutoSize = true, FlowDirection = FlowDirection.RightToLeft, Dock = DockStyle.Fill,
            Margin = new Padding(0, 8, 0, 0)
        };
        var copy = new Button {
            Text = "导入已有数据", Size = new Size(132, 38), Enabled = problem == null,
            BackColor = problem == null ? Color.FromArgb(166, 58, 20) : Color.Gainsboro,
            ForeColor = Color.White, FlatStyle = FlatStyle.Flat
        };
        copy.FlatAppearance.BorderSize = 0;
        var fresh = new Button { Text = "全新开始", Size = new Size(108, 38), DialogResult = DialogResult.OK };
        actions.Controls.Add(copy);
        actions.Controls.Add(fresh);
        body.Controls.Add(actions);
        form.Controls.Add(body);
        form.ResumeLayout(true);

        bool busy = false;
        form.FormClosing += (sender, e) => e.Cancel = busy;
        copy.Click += async delegate {
            if (busy || problem != null) return;
            busy = true;
            copy.Enabled = fresh.Enabled = status.Visible = false;
            copy.Text = "正在导入…";
            progress.Value = 0;
            progress.Visible = true;
            IProgress<int> report = new Progress<int>(value => {
                if (busy) progress.Value = Math.Max(0, Math.Min(100, value));
            });
            try
            {
                await Task.Run(() => import(report.Report));
                busy = false;
                form.DialogResult = DialogResult.OK;
            }
            catch (Exception)
            {
                busy = progress.Visible = false;
                status.Text = "导入未完成。请退出普通版，检查磁盘空间和目录权限后重试。";
                copy.Text = "重试导入";
                copy.Enabled = fresh.Enabled = status.Visible = true;
            }
        };
        return form;
    }
}
