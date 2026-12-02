using Microsoft.Data.Sqlite;

namespace TypeLeast.Core;

/// <summary>Stores individual DPAPI ciphertexts and opaque IDs in SQLite.</summary>
internal sealed class HistoryDatabase(string path)
{
    public SqliteConnection Open()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        var connection = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = path,
            Pooling = false,
            DefaultTimeout = 3
        }.ToString());
        try
        {
            connection.Open();
            using var secure = connection.CreateCommand();
            secure.CommandText = "PRAGMA secure_delete=ON";
            secure.ExecuteNonQuery();
            return connection;
        }
        catch
        {
            connection.Dispose();
            throw;
        }
    }

    public static bool Initialize(SqliteTransaction transaction)
    {
        using var version = Command(transaction, "PRAGMA user_version");
        return Convert.ToInt64(version.ExecuteScalar()) switch
        {
            0 => CreateSchema(transaction),
            1 => false,
            _ => throw new InvalidDataException("Unsupported history schema")
        };
    }

    private static bool CreateSchema(SqliteTransaction transaction)
    {
        using var schema = Command(transaction, """
            CREATE TABLE history(sequence INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, sealed BLOB NOT NULL);
            CREATE TABLE profile(singleton INTEGER PRIMARY KEY CHECK(singleton = 1), sealed BLOB NOT NULL);
            PRAGMA user_version=1;
            """);
        schema.ExecuteNonQuery();
        return true;
    }

    public static List<(string Id, byte[] Data)> Read(SqliteTransaction transaction)
    {
        using var command = Command(transaction, "SELECT id, sealed FROM history ORDER BY sequence DESC");
        using var reader = command.ExecuteReader();
        var rows = new List<(string, byte[])>();
        while (reader.Read())
            rows.Add((reader.GetString(0), (byte[])reader.GetValue(1)));
        return rows;
    }

    public static void Put(SqliteTransaction transaction, string id, byte[] ciphertext)
    {
        using var command = Command(transaction, """
            INSERT INTO history(id, sealed) VALUES ($id, $sealed)
            ON CONFLICT(id) DO UPDATE SET sealed = excluded.sealed
            """);
        command.Parameters.AddWithValue("$id", id);
        command.Parameters.Add("$sealed", SqliteType.Blob).Value = ciphertext;
        command.ExecuteNonQuery();
    }

    public static void Remove(SqliteTransaction transaction, string id)
    {
        using var command = Command(transaction, "DELETE FROM history WHERE id = $id");
        command.Parameters.AddWithValue("$id", id);
        command.ExecuteNonQuery();
    }

    public static byte[]? ReadProfile(SqliteTransaction transaction)
    {
        using var command = Command(transaction, "SELECT sealed FROM profile WHERE singleton = 1");
        return command.ExecuteScalar() as byte[];
    }

    public static void WriteProfile(SqliteTransaction transaction, byte[]? ciphertext)
    {
        using var command = Command(transaction, ciphertext is null
            ? "DELETE FROM profile"
            : "INSERT INTO profile(singleton, sealed) VALUES (1, $sealed) ON CONFLICT(singleton) DO UPDATE SET sealed = excluded.sealed");
        if (ciphertext is not null)
            command.Parameters.Add("$sealed", SqliteType.Blob).Value = ciphertext;
        command.ExecuteNonQuery();
    }

    private static SqliteCommand Command(SqliteTransaction transaction, string sql)
    {
        var command = transaction.Connection!.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = sql;
        return command;
    }
}
