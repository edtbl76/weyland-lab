with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNATCOLL.JSON;
with GNATCOLL.SQL.Postgres;

with Golden.Http;

package body PgStore is

   use GNATCOLL.SQL.Exec;
   use Ada.Strings.Unbounded;

   Items_Table : constant String :=
     "CREATE TABLE IF NOT EXISTS items ("
     & " id BIGSERIAL PRIMARY KEY,"
     & " name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),"
     & " tags TEXT[] NOT NULL DEFAULT '{}')";

   --  every row as id, name and the tags as a JSON array (a text[] literal would need its own parsing)
   Columns : constant String := "id::int, name, array_to_json(tags)::text";

   protected body Mutex is
      entry Seize when not Busy is
      begin
         Busy := True;
      end Seize;

      procedure Release is
      begin
         Busy := False;
      end Release;
   end Mutex;

   procedure Check (C : Database_Connection; What : String) is
   begin
      if not Success (C) then
         raise Store_Error with What & ": " & Last_Error_Message (C);
      end if;
   end Check;

   procedure Run (C : Database_Connection; SQL : String; Params : SQL_Parameters := No_Parameters) is
   begin
      Execute (C, SQL, Params);
      Check (C, SQL);
   end Run;

   function To_Item (R : Forward_Cursor) return Golden.Stores.Item is
      Tags   : Golden.Stores.String_Vectors.Vector;
      Parsed : constant GNATCOLL.JSON.Read_Result := GNATCOLL.JSON.Read (Value (R, 2));
   begin
      if not Parsed.Success then
         raise Store_Error with "tags are not a JSON array: " & Value (R, 2);
      end if;
      declare
         Arr : constant GNATCOLL.JSON.JSON_Array := Parsed.Value.Get;
      begin
         for I in 1 .. GNATCOLL.JSON.Length (Arr) loop
            Tags.Append (String'(GNATCOLL.JSON.Get (Arr, I).Get));
         end loop;
      end;
      return (Id => Integer_Value (R, 0), Name => To_Unbounded_String (Value (R, 1)), Tags => Tags);
   end To_Item;

   --  library-level, like Item_Store_Access: a store outlives the call that made it
   type Pg_Store_Access is access all Pg_Store;

   --  postgresql://user:password@host:port/database (every part but the host optional)
   function Make (URL : String) return Golden.Stores.Item_Store_Access is
      use Ada.Strings.Fixed;
      Scheme : constant Natural := Index (URL, "://");
      Rest   : constant String := (if Scheme = 0 then "" else URL (Scheme + 3 .. URL'Last));
      At_Pos : constant Natural := Index (Rest, "@", Ada.Strings.Backward);
      Auth   : constant String := (if At_Pos = 0 then "" else Rest (Rest'First .. At_Pos - 1));
      Place  : constant String := (if At_Pos = 0 then Rest else Rest (At_Pos + 1 .. Rest'Last));
      Slash  : constant Natural := Index (Place, "/");
      Server : constant String := (if Slash = 0 then Place else Place (Place'First .. Slash - 1));
      Db     : constant String := (if Slash = 0 then "" else Place (Slash + 1 .. Place'Last));
      Colon  : constant Natural := Index (Server, ":");
      Host   : constant String := (if Colon = 0 then Server else Server (Server'First .. Colon - 1));
      Port   : constant Integer := (if Colon = 0 then -1 else Integer'Value (Server (Colon + 1 .. Server'Last)));
      Sep    : constant Natural := Index (Auth, ":");
      User   : constant String := (if Sep = 0 then Auth else Auth (Auth'First .. Sep - 1));
      Pass   : constant String := (if Sep = 0 then "" else Auth (Sep + 1 .. Auth'Last));
      Store  : constant Pg_Store_Access := new Pg_Store;
   begin
      if Scheme = 0 or else Host = "" or else Db = "" then
         raise Store_Error with "not a postgresql://user:password@host:port/database URL";
      end if;
      Store.Description := GNATCOLL.SQL.Postgres.Setup
        (Database => Db, User => User, Host => Host, Password => Pass, Port => Port, SSL => GNATCOLL.SQL.Postgres.Disable);
      return Golden.Stores.Item_Store_Access (Store);
   end Make;

   --  Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue
   --  behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07).
   overriding procedure Open (S : in out Pg_Store) is
   begin
      S.Connection := S.Description.Build_Connection;
      Automatic_Transactions (S.Connection, False);
      Run (S.Connection, "BEGIN");
      begin
         Run (S.Connection, "SET LOCAL client_min_messages TO warning");
         Run (S.Connection, "SELECT pg_advisory_xact_lock($1)", [1 => As_Bigint (Migration_Lock)]);
         Run (S.Connection, Items_Table);
         Run (S.Connection, "COMMIT");
      exception
         when others =>
            Execute (S.Connection, "ROLLBACK");
            raise;
      end;
   end Open;

   overriding procedure Close (S : in out Pg_Store) is
   begin
      Free (S.Connection);
   end Close;

   overriding procedure Create
     (S : in out Pg_Store; Name : String; Tags : Golden.Stores.String_Vectors.Vector; Created : out Golden.Stores.Item)
   is
      R    : Forward_Cursor;
      Json : Unbounded_String;
   begin
      for T of Tags loop
         Append (Json, (if Length (Json) > 0 then "," else "") & Golden.Http.Json_String (T));
      end loop;
      S.Lock.Seize;
      begin
         Fetch (R, S.Connection, "INSERT INTO items (name, tags) VALUES ($1, ARRAY(SELECT json_array_elements_text($2::json)))"
                & " RETURNING " & Columns, [+Name, +("[" & To_String (Json) & "]")]);
         Check (S.Connection, "INSERT INTO items");
         if not Has_Row (R) then
            raise Store_Error with "INSERT returned no row";
         end if;
         Created := To_Item (R);
      exception
         when others =>
            S.Lock.Release;
            raise;
      end;
      S.Lock.Release;
   end Create;

   overriding procedure Get
     (S : in out Pg_Store; Id : Positive; Found : out Boolean; Result : out Golden.Stores.Item)
   is
      R : Forward_Cursor;
   begin
      S.Lock.Seize;
      begin
         Fetch (R, S.Connection, "SELECT " & Columns & " FROM items WHERE id = $1", [+Id]);
         Check (S.Connection, "SELECT an item");
         Found := Has_Row (R);
         Result := (if Found then To_Item (R) else (others => <>));
      exception
         when others =>
            S.Lock.Release;
            raise;
      end;
      S.Lock.Release;
   end Get;

   overriding function List
     (S : in out Pg_Store; Limit : Positive; Offset : Natural) return Golden.Stores.Item_Vectors.Vector
   is
      R      : Forward_Cursor;
      Result : Golden.Stores.Item_Vectors.Vector;
   begin
      S.Lock.Seize;
      begin
         Fetch (R, S.Connection, "SELECT " & Columns & " FROM items ORDER BY id LIMIT $1 OFFSET $2", [+Limit, +Offset]);
         Check (S.Connection, "SELECT items");
         while Has_Row (R) loop
            Result.Append (To_Item (R));
            Next (R);
         end loop;
      exception
         when others =>
            S.Lock.Release;
            raise;
      end;
      S.Lock.Release;
      return Result;
   end List;

end PgStore;
