using System;
using System.Threading.Tasks;
using System.Windows.Threading;
using TypeLeast.Core;
using TypeLeast.Ui;

namespace TypeLeast;

/// <summary>
/// In-app updates as one piece: the check on every launch and window open (offering a found
/// version with 立即更新 / 稍后 when 更新提醒 is on, UpdatePolicy; nothing installs without that
/// choice), 检查更新 in settings, and the download, check and install with the progress window.
/// The app is reached only through the delegates it is given.
/// </summary>
internal sealed class UpdateController(AppSettings settings, Dispatcher dispatcher,
    Func<string?> busyReason, Func<bool> quitting, Action<string> setHint, Action changed, Action quit)
{
    /// <summary>A newer Windows release found by the last check, or null.</summary>
    public WindowsReleaseInfo? Available { get; private set; }
    public bool Updating { get; private set; }

    private bool checking;
    /// <summary>The version offered in this run: after 稍后 it is not offered again until the next
    /// launch (设置 → 服务与更新 can still install it).</summary>
    private string? offered;

    /// <summary>On every launch and every time the window is opened.</summary>
    public async Task AutoCheck()
    {
        if (checking || Updating || quitting() || Environment.GetEnvironmentVariable("TYPELEAST_HOME") is not null) return;
        checking = true;
        try
        {
            try
            {
                var newest = await Updater.NewestAsync();
                if (newest is not null && WindowsRelease.IsNewer(newest.Version, Updater.CurrentVersion) && Available?.Version != newest.Version)
                {
                    Available = newest;
                    changed();
                    if (!settings.AutoUpdate) setHint(L10n.T("有新版本 {0}，可在「设置 → 服务与更新」更新。", newest.Version));
                }
            }
            catch (Exception e) when (e is System.Net.Http.HttpRequestException or TaskCanceledException or System.Text.Json.JsonException) { }
            // Not while a dictation or Prompt Beta's questions are open: the next window open asks.
            if (UpdatePolicy.ShouldOffer(Available, settings.AutoUpdate, offered, busyReason() is not null))
            {
                var update = Available!;
                offered = update.Version;
                var offer = new UpdateOfferWindow(update, Updater.CurrentVersion, Updater.IsInstalledCopy);
                offer.ShowDialog();
                if (!offer.UpdateNow)
                {
                    setHint(L10n.T("有新版本 {0}，可在「设置 → 服务与更新」更新。", update.Version));
                    return;
                }
                Log.Write("update.accept", update.Version);
                if (await Install() is { } error) setHint(error);
            }
        }
        finally { checking = false; }
    }

    /// <summary>检查更新 in settings: a line saying what was found.</summary>
    public async Task<string> Check()
    {
        try
        {
            var newest = await Updater.NewestAsync();
            Available = newest is not null && WindowsRelease.IsNewer(newest.Version, Updater.CurrentVersion) ? newest : null;
            changed();
            return newest is null ? L10n.T("没有找到带 Windows 安装包的版本。")
                : Available is not null ? L10n.T("有新版本 {0}。", newest.Version) + (newest.Summary.Length > 0 ? "\n" + L10n.T("更新内容") + "\n" + newest.Summary : "")
                : L10n.T("已是最新版本（{0}）。", Updater.CurrentVersion);
        }
        catch (Exception e) when (e is System.Net.Http.HttpRequestException or TaskCanceledException or System.Text.Json.JsonException)
        {
            return L10n.T("连不上发布页，请检查网络。");
        }
    }

    /// <summary>Download, check and install the available update; returns an error message, or null when the installer started.</summary>
    public async Task<string?> Install()
    {
        if (Available is not { } release || Updating) return null;
        if (busyReason() is { } busy) return busy;
        if (!Updater.IsInstalledCopy) { Shell.Open(release.PageUrl.Length > 0 ? release.PageUrl : "https://github.com/FlaxXTT/Typeleast/releases"); return L10n.T("便携版请到发布页下载。"); }
        Updating = true;
        changed();
        var progress = new UpdateProgressWindow();
        progress.Start(release.Version, release.Summary);
        var lastReport = DateTime.MinValue;
        string? setup = null;
        try
        {
            setup = await Updater.DownloadAsync(release, mode: settings.UpdateSource, progress: (stage, received, total, source) =>
            {
                // From the download thread; a few updates a second are plenty.
                var now = DateTime.UtcNow;
                if (stage == UpdateStage.Downloading && received > 0 && received != total && now - lastReport < TimeSpan.FromMilliseconds(100)) return;
                lastReport = now;
                dispatcher.InvokeAsync(() => progress.Report(stage, received, total, source));
            });
            // The download takes a while: never quit in the middle of a dictation, or a Prompt Beta
            // clarification, started meanwhile.
            while (!quitting() && busyReason() is not null) await Task.Delay(1000);
            if (quitting()) { progress.Close(); return null; }
            Log.Write("update.install", release.Version);
            progress.Report(UpdateStage.Installing, 0, null);
            Updater.RunInstaller(setup);
            setup = null; // The running installer still needs the downloaded file.
            quit();
            return null;
        }
        catch (Exception e) when (e is System.Net.Http.HttpRequestException or TaskCanceledException or InvalidOperationException or System.IO.IOException or System.ComponentModel.Win32Exception)
        {
            progress.Close();
            Log.Write("update.fail", e.GetType().Name);
            return e is InvalidOperationException ? e.Message : L10n.T("下载失败，请稍后重试。");
        }
        finally
        {
            if (setup is not null) Updater.DeleteDownload(setup);
            Updating = false;
            changed();
        }
    }
}
