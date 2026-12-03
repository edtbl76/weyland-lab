--  The HTTP-side rules: the error envelope (C3), the request id and the access-log line (C4), the query, id and body
--  rules (C2). A rule that fails fills in a Problem; the dispatcher answers it as the envelope. Free of AWS, so the
--  tests call them directly too.
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

with Golden.Stores;

package Golden.Http is

   use Ada.Strings.Unbounded;

   type Field_Error is record
      Field, Message : Unbounded_String;
   end record;

   package Field_Vectors is new Ada.Containers.Vectors (Positive, Field_Error);

   type Problem is record
      Status        : Natural := 0;   --  0: no problem
      Code, Message : Unbounded_String;
      Fields        : Field_Vectors.Vector;
   end record;

   function Is_Problem (P : Problem) return Boolean is (P.Status /= 0);

   procedure Add_Field (P : in out Problem; Field, Message : String);
   --  Names a failing field and makes P the 422 validation_failed problem.

   function Not_Found (Message : String) return Problem;
   function Not_Ready return Problem;
   function Internal return Problem;

   function Json_String (S : String) return String;
   --  S as a JSON string literal, quotes included (", \ and control characters escaped; "/" left as it is).

   function Envelope (P : Problem; Request_Id : String) return String;
   --  C3's one error shape: {"error":{"code","message","request_id"[,"fields"]}}.

   function Request_Id (Sent : String) return String;
   --  The id to use: the one sent, or a new 32-hex one.

   function Access_Line
     (Method, Path : String; Status : Natural; Request_Id : String; Took : Duration) return String;
   --  C4's JSON access-log line, in the order every ecosystem writes it.

   procedure Int_Param
     (Raw : String; Present : Boolean; Name : String; Fallback, Low, High : Integer;
      Value : out Integer; P : in out Problem);
   --  C2's rule for a query parameter: the default when absent, else an integer in [Low, High] or a 422 naming it.

   procedure Item_Id (Raw : String; Id : out Natural; P : in out Problem);
   --  C2's rule for the path id: a positive integer or a 422 naming it.

   procedure Item_Body
     (Raw : String; Name : out Unbounded_String; Tags : out Golden.Stores.String_Vectors.Vector;
      P : in out Problem);
   --  C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field
   --  named.

   function Char_Length (S : String) return Natural;
   --  Characters in UTF-8 S, not bytes.

   function Item_Json (I : Golden.Stores.Item) return String;

end Golden.Http;
