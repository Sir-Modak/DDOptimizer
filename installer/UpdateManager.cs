using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Windows.Forms;

namespace DDOptimizerSetup
{
    internal sealed class ManagerForm : Form
    {
        private readonly string directManifestUrl;
        private readonly ComboBox installations = new ComboBox();
        private readonly Label installStatus = new Label();
        private readonly Label updateStatus = new Label();
        private readonly LinkLabel releaseNotes = new LinkLabel();
        private readonly TextBox log = new TextBox();
        private readonly Button check = new Button();
        private readonly Button apply = new Button();
        private readonly Button uninstall = new Button();
        private readonly Button refresh = new Button();
        private readonly ProgressBar progress = new ProgressBar();
        private readonly BackgroundWorker updateWorker = new BackgroundWorker();
        private UpdateCheckResult available;

        internal ManagerForm(string manifestUrl)
        {
            directManifestUrl = manifestUrl;
            Text = "DDOptimizer 0.2.1 — менеджер";
            Font = new Font("Segoe UI", 9F);
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = new Size(720, 500);
            Size = new Size(780, 560);
            MaximizeBox = false;

            TableLayoutPanel root = new TableLayoutPanel();
            root.Dock = DockStyle.Fill;
            root.Padding = new Padding(18);
            root.ColumnCount = 1;
            root.RowCount = 10;
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100F));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(root);

            Label title = new Label();
            title.Text = "DDOptimizer 0.2.1 — менеджер";
            title.Font = new Font(Font.FontFamily, 18F, FontStyle.Bold);
            title.AutoSize = true;
            root.Controls.Add(title);

            Label source = new Label();
            source.Text = String.IsNullOrWhiteSpace(directManifestUrl)
                ? "Канал обновлений: GitHub Releases (stable). Сеть используется только после нажатия «Проверить обновления»."
                : "Канал обновлений: явно заданный direct HTTPS manifest. Сеть используется только после нажатия «Проверить обновления».";
            source.AutoSize = true;
            source.MaximumSize = new Size(720, 0);
            source.Margin = new Padding(0, 4, 0, 12);
            root.Controls.Add(source);

            TableLayoutPanel gameRow = new TableLayoutPanel();
            gameRow.Dock = DockStyle.Top;
            gameRow.AutoSize = true;
            gameRow.ColumnCount = 3;
            gameRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            gameRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100F));
            gameRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            gameRow.Controls.Add(new Label { Text = "Установка DD:", AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(0, 6, 8, 0) }, 0, 0);
            installations.DropDownStyle = ComboBoxStyle.DropDownList;
            installations.Dock = DockStyle.Fill;
            installations.SelectedIndexChanged += delegate { RefreshState(); };
            gameRow.Controls.Add(installations, 1, 0);
            refresh.Text = "Обновить список";
            refresh.AutoSize = true;
            refresh.Click += delegate { LoadInstallations(); };
            gameRow.Controls.Add(refresh, 2, 0);
            root.Controls.Add(gameRow);

            installStatus.AutoSize = true;
            installStatus.MaximumSize = new Size(720, 0);
            installStatus.Margin = new Padding(0, 8, 0, 8);
            root.Controls.Add(installStatus);

            updateStatus.AutoSize = true;
            updateStatus.MaximumSize = new Size(720, 0);
            updateStatus.Text = "Обновления ещё не проверялись.";
            updateStatus.Margin = new Padding(0, 0, 0, 4);
            root.Controls.Add(updateStatus);

            releaseNotes.Text = "Открыть описание выпуска";
            releaseNotes.AutoSize = true;
            releaseNotes.Visible = false;
            releaseNotes.LinkClicked += OpenReleaseNotes;
            root.Controls.Add(releaseNotes);

            FlowLayoutPanel buttons = new FlowLayoutPanel();
            buttons.AutoSize = true;
            buttons.Dock = DockStyle.Top;
            buttons.FlowDirection = FlowDirection.LeftToRight;
            check.Text = "Проверить обновления";
            check.AutoSize = true;
            check.Padding = new Padding(10, 4, 10, 4);
            check.Click += CheckUpdates;
            buttons.Controls.Add(check);
            apply.Text = "Скачать и установить";
            apply.AutoSize = true;
            apply.Padding = new Padding(10, 4, 10, 4);
            apply.Enabled = false;
            apply.Click += DownloadAndInstall;
            buttons.Controls.Add(apply);
            uninstall.Text = "Удалить DDOptimizer";
            uninstall.AutoSize = true;
            uninstall.Padding = new Padding(10, 4, 10, 4);
            uninstall.Click += Uninstall;
            buttons.Controls.Add(uninstall);
            Button close = new Button();
            close.Text = "Закрыть";
            close.AutoSize = true;
            close.Padding = new Padding(10, 4, 10, 4);
            close.Click += delegate { Close(); };
            buttons.Controls.Add(close);
            root.Controls.Add(buttons);

            progress.Dock = DockStyle.Top;
            progress.Style = ProgressBarStyle.Marquee;
            progress.MarqueeAnimationSpeed = 30;
            progress.Visible = false;
            progress.Margin = new Padding(0, 8, 0, 8);
            root.Controls.Add(progress);

            log.Dock = DockStyle.Fill;
            log.Multiline = true;
            log.ReadOnly = true;
            log.ScrollBars = ScrollBars.Vertical;
            log.BackColor = SystemColors.Window;
            log.Font = new Font("Consolas", 8.5F);
            root.Controls.Add(log);

            Label footer = new Label();
            footer.Text = "Текущая версия: 0.2.1. Обновление не выполняется автоматически и не требует запущенного Steam.";
            footer.AutoSize = true;
            footer.MaximumSize = new Size(720, 0);
            footer.Margin = new Padding(0, 10, 0, 0);
            root.Controls.Add(footer);

            updateWorker.DoWork += UpdateWorkerDoWork;
            updateWorker.RunWorkerCompleted += UpdateWorkerCompleted;
            Shown += delegate { LoadInstallations(); };
        }

        private GameInstallation Selected { get { return installations.SelectedItem as GameInstallation; } }

        private void LoadInstallations()
        {
            string previous = Selected == null ? RegistryIntegration.ReadInstallLocation() : Selected.Root;
            installations.Items.Clear();
            foreach (GameInstallation item in SteamLocator.Find())
                if (item.HasJournal || item.Installed || item.PreviousInstalled) installations.Items.Add(item);
            if (installations.Items.Count > 0)
            {
                int index = 0;
                for (int i = 0; i < installations.Items.Count; i++)
                {
                    GameInstallation item = (GameInstallation)installations.Items[i];
                    if (!String.IsNullOrEmpty(previous) && String.Equals(item.Root, previous, StringComparison.OrdinalIgnoreCase))
                    { index = i; break; }
                }
                installations.SelectedIndex = index;
            }
            available = null;
            releaseNotes.Visible = false;
            apply.Enabled = false;
            RefreshState();
        }

        private void RefreshState()
        {
            GameInstallation item = Selected;
            if (item == null)
            {
                installStatus.Text = "Установленная DDOptimizer не найдена. Для новой установки запустите DDOptimizer-Setup.exe.";
                installStatus.ForeColor = Color.DarkOrange;
                check.Enabled = uninstall.Enabled = false;
                return;
            }
            if (!item.Installed || !item.EnvironmentHealthy)
            {
                installStatus.Text = item.EnvironmentHealthy
                    ? "Выбрана не текущая DDOptimizer 0.2.1. Обновление через manager недоступно."
                    : "Установка DDOptimizer повреждена или конфликтует: " + item.EnvironmentProblem;
                installStatus.ForeColor = Color.DarkRed;
                check.Enabled = false;
                uninstall.Enabled = item.HasJournal;
                return;
            }
            installStatus.Text = "DDOptimizer 0.2.1 установлен и готов к проверке обновлений.";
            installStatus.ForeColor = Color.DarkGreen;
            check.Enabled = !updateWorker.IsBusy;
            uninstall.Enabled = !updateWorker.IsBusy;
        }

        private IUpdateSource CreateSource()
        {
            return String.IsNullOrWhiteSpace(directManifestUrl)
                ? (IUpdateSource)new GitHubReleaseUpdateSource(false)
                : new DirectUrlUpdateSource(directManifestUrl);
        }

        private void CheckUpdates(object sender, EventArgs e)
        {
            if (updateWorker.IsBusy || Selected == null || !Selected.Installed) return;
            available = null;
            apply.Enabled = false;
            releaseNotes.Visible = false;
            updateStatus.Text = "Проверка обновлений…";
            log.AppendText("Проверка обновлений запущена по явному запросу пользователя.\r\n");
            SetBusy(true);
            try
            {
                updateWorker.RunWorkerAsync(new UpdateWorkRequest
                {
                    Download = false,
                    Source = CreateSource(),
                    GameRoot = Selected.Root
                });
            }
            catch (Exception ex)
            {
                SetBusy(false);
                updateStatus.Text = "Проверка не запущена: " + ex.Message;
            }
        }

        private void DownloadAndInstall(object sender, EventArgs e)
        {
            if (updateWorker.IsBusy || available == null || available.Status != UpdateCheckStatus.Available || Selected == null) return;
            DialogResult answer = MessageBox.Show(this,
                "Скачать DDOptimizer " + available.Manifest.Version + ", проверить SHA256 и установить обновление?\n\n" +
                "Dynamic Dungeons Editor должен быть закрыт. При отказе transaction текущая рабочая версия должна сохраниться.",
                "DDOptimizer — обновление", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (answer != DialogResult.Yes) return;

            updateStatus.Text = "Скачивание и проверка пакета…";
            SetBusy(true);
            updateWorker.RunWorkerAsync(new UpdateWorkRequest
            {
                Download = true,
                Check = available,
                GameRoot = Selected.Root
            });
        }

        private void Uninstall(object sender, EventArgs e)
        {
            if (updateWorker.IsBusy || Selected == null) return;
            DialogResult answer = MessageBox.Show(this,
                "Удалить DDOptimizer из выбранной установки и восстановить сохранённую конфигурацию?",
                "DDOptimizer — удаление", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (answer != DialogResult.Yes) return;
            SetBusy(true);
            OperationResult result = InstallerEngine.Execute(new OperationRequest
            {
                Install = false,
                Root = Selected.Root,
                RestoreConfig = true
            });
            SetBusy(false);
            log.AppendText(result.Summary + "\r\n");
            if (!String.IsNullOrWhiteSpace(result.Details)) log.AppendText(result.Details.Trim() + "\r\n");
            MessageBox.Show(this, result.Summary, "DDOptimizer", MessageBoxButtons.OK,
                result.Success ? MessageBoxIcon.Information : MessageBoxIcon.Error);
            LoadInstallations();
        }

        private void OpenReleaseNotes(object sender, LinkLabelLinkClickedEventArgs e)
        {
            if (available == null || available.Manifest == null || available.Manifest.ReleaseNotesUri == null) return;
            try
            {
                ProcessStartInfo info = new ProcessStartInfo(available.Manifest.ReleaseNotesUri.AbsoluteUri);
                info.UseShellExecute = true;
                Process.Start(info);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Не удалось открыть release notes: " + ex.Message, "DDOptimizer",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void SetBusy(bool busy)
        {
            progress.Visible = busy;
            installations.Enabled = refresh.Enabled = !busy;
            check.Enabled = uninstall.Enabled = !busy && Selected != null && Selected.Installed && Selected.EnvironmentHealthy;
            apply.Enabled = !busy && available != null && available.Status == UpdateCheckStatus.Available;
        }

        private void UpdateWorkerDoWork(object sender, DoWorkEventArgs e)
        {
            UpdateWorkRequest request = (UpdateWorkRequest)e.Argument;
            UpdateWorkResult result = new UpdateWorkResult();
            result.Download = request.Download;
            result.GameRoot = request.GameRoot;
            try
            {
                UpdateClient client = new UpdateClient(new HttpsUpdateTransport());
                if (request.Download)
                    result.Prepared = client.DownloadAndPrepare(request.Check);
                else
                    result.Check = client.Check(request.Source, Constants.Version, Constants.Version);
            }
            catch (Exception ex)
            {
                result.Error = ex;
            }
            e.Result = result;
        }

        private void UpdateWorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            SetBusy(false);
            UpdateWorkResult result = e.Error != null
                ? new UpdateWorkResult { Error = e.Error }
                : (UpdateWorkResult)e.Result;
            if (result.Error != null)
            {
                updateStatus.Text = "Обновление не выполнено: " + result.Error.Message;
                log.AppendText(updateStatus.Text + "\r\n");
                return;
            }

            if (!result.Download)
            {
                available = result.Check;
                updateStatus.Text = available.Message;
                log.AppendText(updateStatus.Text + "\r\n");
                releaseNotes.Visible = available.Manifest != null && available.Manifest.ReleaseNotesUri != null;
                apply.Enabled = available.Status == UpdateCheckStatus.Available;
                return;
            }

            PreparedUpdate prepared = result.Prepared;
            try
            {
                Process child = UpdateHandoff.Start(prepared, result.GameRoot, Process.GetCurrentProcess().Id);
                int childPid = child.Id;
                child.Dispose();
                updateStatus.Text = "Пакет проверен. Управление передано новому setup (PID " + childPid + ").";
                log.AppendText(updateStatus.Text + "\r\n");
                BeginInvoke((MethodInvoker)delegate { Close(); });
            }
            catch (Exception ex)
            {
                if (prepared != null) UpdatePackage.TryDeleteTree(prepared.TempDirectory);
                updateStatus.Text = "Пакет проверен, но новый setup не запущен: " + ex.Message;
                log.AppendText(updateStatus.Text + "\r\n");
                MessageBox.Show(this, updateStatus.Text, "DDOptimizer", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private sealed class UpdateWorkRequest
        {
            internal bool Download;
            internal IUpdateSource Source;
            internal UpdateCheckResult Check;
            internal string GameRoot;
        }

        private sealed class UpdateWorkResult
        {
            internal bool Download;
            internal UpdateCheckResult Check;
            internal PreparedUpdate Prepared;
            internal string GameRoot;
            internal Exception Error;
        }
    }

    internal static class UpdateApply
    {
        internal static int Run(string gameRoot, int managerPid, string tempRoot)
        {
            try
            {
                if (String.IsNullOrWhiteSpace(gameRoot)) throw new InvalidDataException("Update DD root is missing.");
                if (managerPid <= 0 || managerPid == Process.GetCurrentProcess().Id) throw new InvalidDataException("Update manager PID is invalid.");
                WaitForManager(managerPid);

                GameInstallation installation = SteamLocator.ValidateBrowsedRoot(gameRoot);
                if (installation == null || !installation.Supported)
                    throw new InvalidDataException("Переданная папка Dynamic Dungeons Editor больше не проходит структурную проверку.");

                OperationResult result = InstallerEngine.Execute(new OperationRequest
                {
                    Install = true,
                    Root = installation.Root,
                    RestoreConfig = true
                });

                MessageBox.Show(result.Summary + (String.IsNullOrWhiteSpace(result.Details) ? "" : "\n\n" + result.Details.Trim()),
                    "DDOptimizer — обновление", MessageBoxButtons.OK,
                    result.Success ? MessageBoxIcon.Information : MessageBoxIcon.Error);
                return result.Success ? 0 : 72;
            }
            catch (Exception ex)
            {
                MessageBox.Show("Обновление не выполнено. Предыдущая рабочая установка не должна заменяться.\n\n" + ex.Message,
                    "DDOptimizer — обновление", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 71;
            }
            finally
            {
                CleanupTemp(tempRoot);
            }
        }

        private static void WaitForManager(int managerPid)
        {
            Process manager = null;
            try
            {
                manager = Process.GetProcessById(managerPid);
                if (!manager.WaitForExit(60000)) throw new InvalidOperationException("Старый manager не завершился; update transaction не запускалась.");
            }
            catch (ArgumentException)
            {
                return;
            }
            finally
            {
                if (manager != null) manager.Dispose();
            }
        }

        private static void CleanupTemp(string tempRoot)
        {
            if (String.IsNullOrWhiteSpace(tempRoot)) return;
            try
            {
                string full = Path.GetFullPath(tempRoot);
                string baseTemp = Path.GetFullPath(Path.GetTempPath()).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
                if (!full.StartsWith(baseTemp, StringComparison.OrdinalIgnoreCase) ||
                    !Path.GetFileName(full).StartsWith("DDOptimizer-Update-", StringComparison.Ordinal))
                    return;

                string self = Path.GetFullPath(Application.ExecutablePath);
                if (Directory.Exists(full))
                {
                    foreach (string file in Directory.GetFiles(full, "*", SearchOption.AllDirectories))
                    {
                        if (String.Equals(Path.GetFullPath(file), self, StringComparison.OrdinalIgnoreCase)) continue;
                        try { File.Delete(file); } catch { }
                    }
                    string[] dirs = Directory.GetDirectories(full, "*", SearchOption.AllDirectories);
                    Array.Sort(dirs, delegate(string a, string b) { return b.Length.CompareTo(a.Length); });
                    foreach (string dir in dirs)
                    {
                        try { if (Directory.Exists(dir) && Directory.GetFileSystemEntries(dir).Length == 0) Directory.Delete(dir); } catch { }
                    }
                }
                RegistryIntegration.ScheduleDelete(self);
                RegistryIntegration.ScheduleDelete(full);
            }
            catch { }
        }
    }
}
