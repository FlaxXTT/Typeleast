using System.Security.Cryptography;
using System.Text;

namespace TypeLeast.Core;

/// <summary>Current-user DPAPI storage with verified migration from the former credential store.</summary>
public sealed class DpapiCredentialStore(string directory, ICredentialStore legacy, Func<bool> allowed,
    IHistoryProtection? protection = null) : ICredentialStore
{
    private readonly IHistoryProtection cipher = protection ?? new DpapiHistoryProtection();
    private readonly object gate = new();

    public string? Read(string account)
    {
        lock (gate)
        {
            if (!allowed()) return null;
            var path = PathFor(account);
            try
            {
                if (File.Exists(path)) return Decode(path);
                var old = legacy.Read(account);
                if (!string.IsNullOrEmpty(old) && Save(path, old) && Decode(path) == old)
                    legacy.Write(account, "");
                return old;
            }
            catch (Exception e) when (StorageError(e)) { return null; }
        }
    }

    public bool Write(string account, string value)
    {
        lock (gate)
        {
            if (!allowed()) return false;
            var path = PathFor(account);
            try
            {
                if (value.Trim().Length == 0)
                {
                    if (!legacy.Write(account, "")) return false;
                    File.Delete(path);
                    return true;
                }
                if (!Save(path, value.Trim())) return false;
                legacy.Write(account, "");
                return true;
            }
            catch (Exception e) when (StorageError(e)) { return false; }
        }
    }

    private string PathFor(string account) => Path.Combine(directory,
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(account))) + ".dpapi");

    private string Decode(string path)
    {
        var info = new FileInfo(path);
        if (info.Length > 65_536 || info.Attributes.HasFlag(FileAttributes.ReparsePoint)) throw new InvalidDataException("Invalid credential file");
        var plain = cipher.Unprotect(File.ReadAllBytes(path));
        try { return Encoding.UTF8.GetString(plain); }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }

    private bool Save(string path, string value)
    {
        Directory.CreateDirectory(directory);
        if (new DirectoryInfo(directory).Attributes.HasFlag(FileAttributes.ReparsePoint)) return false;
        var temp = path + "." + Guid.NewGuid().ToString("N");
        var plain = Encoding.UTF8.GetBytes(value);
        try
        {
            using (var file = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                file.Write(cipher.Protect(plain));
                file.Flush(true);
            }
            File.Move(temp, path, overwrite: true);
            return true;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain);
            try { File.Delete(temp); } catch (IOException) { }
        }
    }

    private static bool StorageError(Exception error) =>
        error is IOException or UnauthorizedAccessException or CryptographicException or PlatformNotSupportedException;
}
