using Microsoft.Data.Sqlite;
using System.Text.Json;
using System.Security.Cryptography;

namespace TypeLeast.Core;

public sealed class HistoryEntry
{
    public string? Task { get; set; }
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public DateTimeOffset Time { get; set; } = DateTimeOffset.Now;
    public string Text { get; set; } = "";
    public string Raw { get; set; } = "";
    public string App { get; set; } = "";
    public bool Fallback { get; set; }
    public string? Reason { get; set; }
    public double Seconds { get; set; }
    public bool Inserted { get; set; }
    public HistoryRequest? Request { get; set; }
    [System.Text.Json.Serialization.JsonIgnore]
    public bool PendingCleanup => Fallback && !Inserted && Text.Length == 0 && Raw.Length > 0 && Task == "dictation";
    public string? AudioId { get; set; }
    /// <summary>What the cleanup model corrected and understood: never inserted, only learned from.</summary>
    public List<TermCorrection>? Corrections { get; set; }
    public string? Intention { get; set; }
}

public sealed record HistoryRequest(string Language, string Strength, string? TranslateTo, string? Variants,
    OnlineASRProvider SpeechProvider = OnlineASRProvider.Local);

/// <summary>Recent dictations, protected at rest with DPAPI; migrates legacy JSON.</summary>
public sealed class LocalHistory
{
    public const int MaxEntries = 500;
    private readonly string path;
    private readonly string? legacyPath;
    private readonly HistoryDatabase database;
    private readonly List<HistoryEntry> entries = new();
    private readonly HashSet<string> storedIds = new(StringComparer.Ordinal);
    private readonly HashSet<string> dirtyIds = new(StringComparer.Ordinal);
    public IReadOnlyList<HistoryEntry> Entries => entries;

    private static readonly byte[] Marker = "TLH1\n"u8.ToArray();
    private readonly IHistoryProtection protection;
    private bool locked;
    private bool accessLocked;
    public string? LastError { get; private set; }
    public long Revision { get; private set; }
    public string Retention { get; private set; } = "forever";
    private HistoryEntry? lastSession;

    public LocalHistory(string path, IHistoryProtection? protection = null, string? legacyPath = null, bool privacyLocked = false)
    {
        this.path = path;
        this.legacyPath = legacyPath;
        this.protection = protection ?? new DpapiHistoryProtection();
        database = new HistoryDatabase(path);
        accessLocked = privacyLocked;
        if (!accessLocked) Load();
    }

    public void SetPrivacyLock(bool value)
    {
        if (accessLocked == value) return;
        accessLocked = value;
        if (value)
        {
            entries.Clear();
            storedIds.Clear();
            dirtyIds.Clear();
            lastSession = null;
        }
        else
        {
            locked = false;
            LastError = null;
            Load();
        }
        Revision++;
    }

    private void Load()
    {
        if (!File.Exists(path) && (legacyPath is null || !File.Exists(legacyPath) && !File.Exists(legacyPath + ".profile")))
            return;

        try
        {
            using (var connection = database.Open())
            using (var transaction = connection.BeginTransaction())
            {
                if (HistoryDatabase.Initialize(transaction))
                    Migrate(transaction);
                foreach (var (id, ciphertext) in HistoryDatabase.Read(transaction))
                {
                    var plain = this.protection.Unprotect(ciphertext);
                    try
                    {
                        var entry = JsonSerializer.Deserialize<HistoryEntry>(plain, Json.Options);
                        Validate(entry);
                        if (entry!.Id != id) throw new JsonException("History ID mismatch");
                        entries.Add(entry);
                        storedIds.Add(id);
                    }
                    finally { CryptographicOperations.ZeroMemory(plain); }
                }
                transaction.Commit();
            }
            // The old files may contain plaintext. Only remove them after the rows have been
            // sealed, read back and committed. A later startup can retry retiring those files.
            RemoveLegacy();
        }
        catch (Exception e) when (IsStorageError(e))
        {
            entries.Clear();
            storedIds.Clear();
            locked = true;
            LastError = "history-unavailable";
        }
    }

    private void Migrate(SqliteTransaction transaction)
    {
        if (legacyPath is null) return;
        if (File.Exists(legacyPath))
        {
            var stored = File.ReadAllBytes(legacyPath);
            var plain = stored.AsSpan().StartsWith(Marker) ? protection.Unprotect(stored[Marker.Length..]) : stored;
            try
            {
                var legacy = JsonSerializer.Deserialize<List<HistoryEntry>>(plain, Json.Options) ?? new();
                var seen = new HashSet<string>(StringComparer.Ordinal);
                foreach (var entry in legacy)
                {
                    Validate(entry);
                    if (!seen.Add(entry.Id)) entry.Id = Guid.NewGuid().ToString("N");
                }
                foreach (var entry in legacy.Take(MaxEntries).Reverse())
                    HistoryDatabase.Put(transaction, entry.Id, Seal(entry));
            }
            finally { CryptographicOperations.ZeroMemory(plain); }
        }
        if (File.Exists(legacyPath + ".profile"))
        {
            var ciphertext = File.ReadAllBytes(legacyPath + ".profile");
            var plain = protection.Unprotect(ciphertext);
            CryptographicOperations.ZeroMemory(plain);
            HistoryDatabase.WriteProfile(transaction, ciphertext);
        }
    }

    private void RemoveLegacy()
    {
        if (legacyPath is null) return;
        File.Delete(legacyPath);
        File.Delete(legacyPath + ".profile");
    }

    private static void Validate(HistoryEntry? entry)
    {
        if (entry is null || string.IsNullOrEmpty(entry.Id) || entry.Text is null || entry.Raw is null || entry.App is null)
            throw new JsonException("Invalid history entry");
    }

    private static bool IsStorageError(Exception e) => e is IOException or JsonException or SqliteException
        or UnauthorizedAccessException or CryptographicException or PlatformNotSupportedException;

    private byte[] Seal(HistoryEntry entry)
    {
        var plain = JsonSerializer.SerializeToUtf8Bytes(entry, Json.Options);
        try { return protection.Protect(plain); }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }

    public HistoryEntry? Last => lastSession ?? Entries.FirstOrDefault();

    public void Add(HistoryEntry entry)
    {
        if (accessLocked) return;
        lastSession = entry;
        if (Retention == "never") return;
        entries.RemoveAll(e => e.Id == entry.Id);
        entries.Insert(0, entry);
        if (entries.Count > MaxEntries) entries.RemoveRange(MaxEntries, entries.Count - MaxEntries);
        dirtyIds.Add(entry.Id);
        Save();
    }

    public void ApplyRetention(string retention, DateTimeOffset? now = null)
    {
        Retention = retention;
        var days = retention switch { "year" => 365, "month" => 30, "week" => 7, "day" => 1, "never" => 0, _ => -1 };
        if (days < 0) return;
        var cutoff = (now ?? DateTimeOffset.Now).AddDays(-days);
        if (entries.RemoveAll(e => retention == "never" || e.Time < cutoff) > 0) Save();
        if (retention == "never") ClearProfile();
    }

    /// <summary>The description learned from History, sealed independently of dictation rows.</summary>
    public string Profile
    {
        get
        {
            if (accessLocked || locked || Retention == "never" || !File.Exists(path)) return "";
            byte[]? plain = null;
            try
            {
                using var connection = database.Open();
                using var transaction = connection.BeginTransaction();
                var ciphertext = HistoryDatabase.ReadProfile(transaction);
                if (ciphertext is null) return "";
                plain = protection.Unprotect(ciphertext);
                return System.Text.Encoding.UTF8.GetString(plain);
            }
            catch (Exception e) when (IsStorageError(e)) { return ""; }
            finally { if (plain is not null) CryptographicOperations.ZeroMemory(plain); }
        }
    }

    public void SetProfile(string text)
    {
        if (accessLocked || locked || Retention == "never") return;
        var value = string.Concat(text.EnumerateRunes().Take(1000).Select(r => r.ToString()));
        var plain = System.Text.Encoding.UTF8.GetBytes(value);
        try { SaveProfile(protection.Protect(plain)); }
        catch (Exception e) when (IsStorageError(e)) { LastError = "history-unavailable"; }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }

    private void ClearProfile()
    {
        if (accessLocked || locked || !File.Exists(path)) return;
        try { SaveProfile(null); }
        catch (Exception e) when (IsStorageError(e)) { LastError = "history-unavailable"; }
    }

    private void SaveProfile(byte[]? ciphertext)
    {
        using var connection = database.Open();
        using var transaction = connection.BeginTransaction();
        HistoryDatabase.Initialize(transaction);
        HistoryDatabase.WriteProfile(transaction, ciphertext);
        transaction.Commit();
    }

    /// <summary>What the description is learned from: the corrections and intentions of the newest entries.</summary>
    public IReadOnlyList<object> LearningItems() => Entries
        .Where(e => (e.Corrections?.Count ?? 0) > 0 || !string.IsNullOrEmpty(e.Intention))
        .Take(100)
        .Select(e => (object)new {
            corrections = (e.Corrections ?? new()).Select(c => new { from = c.From, to = c.To }).ToList(),
            intention = e.Intention ?? "" })
        .ToList();

    public void Update(HistoryEntry entry)
    {
        var index = entries.FindIndex(e => e.Id == entry.Id);
        if (index < 0) return;
        entries[index] = entry;
        if (lastSession?.Id == entry.Id) lastSession = entry;
        dirtyIds.Add(entry.Id);
        Save();
    }

    public void Remove(string id)
    {
        if (accessLocked) return;
        if (lastSession?.Id == id) lastSession = null;
        entries.RemoveAll(e => e.Id == id);
        Save();
    }

    public void Clear()
    {
        if (accessLocked) return;
        try {
            RemoveLegacy();
            // Only the explicit Delete All History action calls this.
            File.Delete(path);
            File.Delete(path + "-journal");
            entries.Clear(); storedIds.Clear(); dirtyIds.Clear();
            lastSession = null; locked = false; LastError = null; Revision++;
        } catch (Exception e) when (IsStorageError(e)) { LastError = "history-unavailable"; }
    }

    /// <summary>Dictations and characters, for the home page.</summary>
    public (int Count, int Characters, double Seconds) Stats() =>
        (Entries.Count, Entries.Sum(e => ActivityLog.CountWords(e.Text)), Entries.Sum(e => e.Seconds));

    private void Save()
    {
        if (locked) { LastError = "history-unavailable"; return; }
        try
        {
            var currentIds = entries.Select(entry => entry.Id).ToHashSet(StringComparer.Ordinal);
            var edited = entries.Where(entry => dirtyIds.Contains(entry.Id) || !storedIds.Contains(entry.Id))
                .Reverse().Select(entry => (entry.Id, Data: Seal(entry))).ToList();
            using var connection = database.Open();
            using var transaction = connection.BeginTransaction();
            HistoryDatabase.Initialize(transaction);
            foreach (var id in storedIds.Except(currentIds))
                HistoryDatabase.Remove(transaction, id);
            foreach (var (id, data) in edited)
                HistoryDatabase.Put(transaction, id, data);
            transaction.Commit();
            storedIds.Clear();
            storedIds.UnionWith(currentIds);
            dirtyIds.Clear();
            LastError = null;
            Revision++;
        }
        catch (Exception e) when (IsStorageError(e)) { LastError = "history-unavailable"; }
    }
}
