--  The ItemStore on Postgres (gnatcoll_postgres), the long tail's integration tier: Postgres only, by design (B268).
--  Registered with the service by Golden.Stores.Register_Postgres_Store (items_backends.adb); the image's build never
--  contains it. Proven against a real Postgres, never a mock.
--
--  GNATCOLL.SQL.Exec does not raise when a statement fails: it records the error. Every statement here is checked
--  (Run, Query), so a failure is an exception, never a silent success. One connection per store, used by one task at a
--  time (AWS serves each connection on its own task; a GNATCOLL connection is not task-safe).
with GNATCOLL.SQL.Exec;

with Golden.Stores;

package PgStore is

   Migration_Lock : constant := 16#676F6C64656E#;
   --  The advisory-lock key the items migration holds; the same constant in every ecosystem ("golden").

   Store_Error : exception;

   function Make (URL : String) return Golden.Stores.Item_Store_Access;
   --  A Postgres store for URL (postgresql://user:password@host:port/database); connects when opened.

   type Pg_Store is limited new Golden.Stores.Item_Store with private;

   overriding procedure Open (S : in out Pg_Store);
   overriding procedure Close (S : in out Pg_Store);
   overriding procedure Create
     (S : in out Pg_Store; Name : String; Tags : Golden.Stores.String_Vectors.Vector; Created : out Golden.Stores.Item);
   overriding procedure Get
     (S : in out Pg_Store; Id : Positive; Found : out Boolean; Result : out Golden.Stores.Item);
   overriding function List
     (S : in out Pg_Store; Limit : Positive; Offset : Natural) return Golden.Stores.Item_Vectors.Vector;

private

   protected type Mutex is
      entry Seize;
      procedure Release;
   private
      Busy : Boolean := False;
   end Mutex;

   type Pg_Store is limited new Golden.Stores.Item_Store with record
      Description : GNATCOLL.SQL.Exec.Database_Description;
      Connection  : GNATCOLL.SQL.Exec.Database_Connection;
      Lock        : Mutex;
   end record;

end PgStore;
