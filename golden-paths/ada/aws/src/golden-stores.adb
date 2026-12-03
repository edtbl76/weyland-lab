with Ada.Environment_Variables;

with Golden.Settings;

package body Golden.Stores is

   protected body Memory_Items is

      procedure Add (Name : String; Tags : String_Vectors.Vector; Created : out Item) is
      begin
         Created := (Id => Natural (Items.Length) + 1, Name => Ada.Strings.Unbounded.To_Unbounded_String (Name),
                     Tags => Tags);
         Items.Append (Created);
      end Add;

      procedure Find (Id : Positive; Found : out Boolean; Result : out Item) is
      begin
         Found := Id <= Natural (Items.Length);
         Result := (if Found then Items (Id) else (others => <>));
      end Find;

      function Slice (Limit : Positive; Offset : Natural) return Item_Vectors.Vector is
         Result : Item_Vectors.Vector;
         Last   : constant Natural := Natural'Min (Natural (Items.Length), Offset + Limit);
      begin
         for I in Offset + 1 .. Last loop
            Result.Append (Items (I));
         end loop;
         return Result;
      end Slice;

      procedure Set_Closed (Value : Boolean) is
      begin
         Is_Closed := Value;
      end Set_Closed;

      function Closed return Boolean is (Is_Closed);

   end Memory_Items;

   overriding procedure Open (S : in out Memory_Store) is
   begin
      S.Items.Set_Closed (False);
   end Open;

   overriding procedure Close (S : in out Memory_Store) is
   begin
      S.Items.Set_Closed (True);
   end Close;

   overriding procedure Create
     (S : in out Memory_Store; Name : String; Tags : String_Vectors.Vector; Created : out Item) is
   begin
      S.Items.Add (Name, Tags, Created);
   end Create;

   overriding procedure Get (S : in out Memory_Store; Id : Positive; Found : out Boolean; Result : out Item) is
   begin
      S.Items.Find (Id, Found, Result);
   end Get;

   overriding function List (S : in out Memory_Store; Limit : Positive; Offset : Natural) return Item_Vectors.Vector
   is (S.Items.Slice (Limit, Offset));

   function Is_Closed (S : Memory_Store) return Boolean is (S.Items.Closed);

   Postgres : Postgres_Factory := null;

   procedure Register_Postgres_Store (Make : Postgres_Factory) is
   begin
      Postgres := Make;
   end Register_Postgres_Store;

   function Missing_Backends return String is (if Postgres = null then "postgres" else "");

   function Store_From_Env return Item_Store_Access is
      use Ada.Environment_Variables;
      URL : constant String := (if Exists ("GOLDEN_DATABASE_URL") then Value ("GOLDEN_DATABASE_URL") else "");
   begin
      if URL = "" then
         return new Memory_Store;
      elsif Postgres = null then
         raise Golden.Settings.Config_Error with Without_Backends & " (missing: " & Missing_Backends & ")";
      end if;
      return Postgres (URL);
   end Store_From_Env;

end Golden.Stores;
