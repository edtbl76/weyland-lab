--  C7: the ItemStore. An interface the dispatcher is built with; the in-memory store is the default, so the service
--  runs with no backend. The Postgres store lives in integration/ (this project + gnatcoll_postgres), which registers it
--  with Register_Postgres_Store; the image's build never carries one, and a configured GOLDEN_DATABASE_URL is then a
--  startup failure, never a silent fallback to memory.
with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

package Golden.Stores is

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   type Item is record
      Id   : Natural := 0;
      Name : Ada.Strings.Unbounded.Unbounded_String;
      Tags : String_Vectors.Vector;
   end record;

   package Item_Vectors is new Ada.Containers.Vectors (Positive, Item);

   type Item_Store is limited interface;
   type Item_Store_Access is access all Item_Store'Class;

   procedure Open (S : in out Item_Store) is abstract;
   procedure Close (S : in out Item_Store) is abstract;
   procedure Create
     (S : in out Item_Store; Name : String; Tags : String_Vectors.Vector; Created : out Item) is abstract;
   procedure Get (S : in out Item_Store; Id : Positive; Found : out Boolean; Result : out Item) is abstract;
   function List (S : in out Item_Store; Limit : Positive; Offset : Natural) return Item_Vectors.Vector is abstract;

   --  The default store. AWS serves each connection on its own task, so the items sit in a protected object.
   type Memory_Store is limited new Item_Store with private;

   overriding procedure Open (S : in out Memory_Store);
   overriding procedure Close (S : in out Memory_Store);
   overriding procedure Create
     (S : in out Memory_Store; Name : String; Tags : String_Vectors.Vector; Created : out Item);
   overriding procedure Get (S : in out Memory_Store; Id : Positive; Found : out Boolean; Result : out Item);
   overriding function List (S : in out Memory_Store; Limit : Positive; Offset : Natural) return Item_Vectors.Vector;
   function Is_Closed (S : Memory_Store) return Boolean;

   --  The registry. Set by the integration program; null in the image's build.
   type Postgres_Factory is access function (URL : String) return Item_Store_Access;

   Without_Backends : constant String := "GOLDEN_DATABASE_URL is set but this build has no Postgres store";

   procedure Register_Postgres_Store (Make : Postgres_Factory);
   function Missing_Backends return String;
   --  What a configured backend needs and this build lacks ("postgres", or "").

   function Store_From_Env return Item_Store_Access;
   --  The store GOLDEN_DATABASE_URL asks for: memory when unset; Postgres when registered; else a Config_Error.

private

   protected type Memory_Items is
      procedure Add (Name : String; Tags : String_Vectors.Vector; Created : out Item);
      procedure Find (Id : Positive; Found : out Boolean; Result : out Item);
      function Slice (Limit : Positive; Offset : Natural) return Item_Vectors.Vector;
      procedure Set_Closed (Value : Boolean);
      function Closed return Boolean;
   private
      Items     : Item_Vectors.Vector;
      Is_Closed : Boolean := False;
   end Memory_Items;

   type Memory_Store is limited new Item_Store with record
      Items : Memory_Items;
   end record;

end Golden.Stores;
