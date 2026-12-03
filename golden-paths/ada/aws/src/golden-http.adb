with Ada.Float_Text_IO;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;

with GNATCOLL.JSON;

package body Golden.Http is

   function Image (N : Integer) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left));

   procedure Add_Field (P : in out Problem; Field, Message : String) is
   begin
      P.Status := 422;
      P.Code := To_Unbounded_String ("validation_failed");
      P.Message := To_Unbounded_String ("the request is invalid");
      P.Fields.Append (Field_Error'(To_Unbounded_String (Field), To_Unbounded_String (Message)));
   end Add_Field;

   function Not_Found (Message : String) return Problem is
     ((Status => 404, Code => To_Unbounded_String ("not_found"), Message => To_Unbounded_String (Message),
       others => <>));

   function Not_Ready return Problem is
     ((Status => 503, Code => To_Unbounded_String ("not_ready"),
       Message => To_Unbounded_String ("the service is starting"), others => <>));

   function Internal return Problem is
     ((Status => 500, Code => To_Unbounded_String ("internal"), Message => To_Unbounded_String ("internal error"),
       others => <>));

   Hex : constant String := "0123456789abcdef";

   function Json_String (S : String) return String is
      R : Unbounded_String := To_Unbounded_String ("""");
   begin
      for C of S loop
         if C = '"' then
            Append (R, "\""");
         elsif C = '\' then
            Append (R, "\\");
         elsif C = ASCII.LF then
            Append (R, "\n");
         elsif C = ASCII.CR then
            Append (R, "\r");
         elsif C = ASCII.HT then
            Append (R, "\t");
         elsif Character'Pos (C) < 32 then
            Append (R, "\u00" & Hex (Character'Pos (C) / 16 + 1) & Hex (Character'Pos (C) mod 16 + 1));
         else
            Append (R, C);
         end if;
      end loop;
      return To_String (R) & """";
   end Json_String;

   function Envelope (P : Problem; Request_Id : String) return String is
      R : Unbounded_String := To_Unbounded_String
        ("{""error"":{""code"":" & Json_String (To_String (P.Code)) & ",""message"":"
         & Json_String (To_String (P.Message)) & ",""request_id"":" & Json_String (Request_Id));
   begin
      if not P.Fields.Is_Empty then
         Append (R, ",""fields"":[");
         for I in P.Fields.First_Index .. P.Fields.Last_Index loop
            Append (R, (if I > P.Fields.First_Index then "," else "")
                    & "{""field"":" & Json_String (To_String (P.Fields (I).Field)) & ",""message"":"
                    & Json_String (To_String (P.Fields (I).Message)) & "}");
         end loop;
         Append (R, "]");
      end if;
      return To_String (R) & "}}";
   end Envelope;

   function New_Request_Id return String is
      use Ada.Streams;
      F     : Stream_IO.File_Type;
      Bytes : Stream_Element_Array (1 .. 16);
      Last  : Stream_Element_Offset;
      R     : String (1 .. 32);
   begin
      Stream_IO.Open (F, Stream_IO.In_File, "/dev/urandom");
      Stream_IO.Read (F, Bytes, Last);
      Stream_IO.Close (F);
      for I in Bytes'Range loop
         R (Integer (I) * 2 - 1) := Hex (Integer (Bytes (I)) / 16 + 1);
         R (Integer (I) * 2) := Hex (Integer (Bytes (I)) mod 16 + 1);
      end loop;
      return R;
   end New_Request_Id;

   function Request_Id (Sent : String) return String is (if Sent /= "" then Sent else New_Request_Id);

   function Fixed (Value : Float; Aft : Natural) return String is
      Buffer : String (1 .. 40);
   begin
      Ada.Float_Text_IO.Put (Buffer, Value, Aft => Aft, Exp => 0);
      return Ada.Strings.Fixed.Trim (Buffer, Ada.Strings.Left);
   end Fixed;

   function Access_Line
     (Method, Path : String; Status : Natural; Request_Id : String; Took : Duration) return String is
     ("{""method"":" & Json_String (Method) & ",""path"":" & Json_String (Path) & ",""status"":" & Image (Status)
      & ",""request_id"":" & Json_String (Request_Id) & ",""duration_ms"":" & Fixed (Float (Took) * 1000.0, 3) & "}");

   function All_Digits (S : String) return Boolean is (for all C of S => C in '0' .. '9');

   procedure Int_Param
     (Raw : String; Present : Boolean; Name : String; Fallback, Low, High : Integer;
      Value : out Integer; P : in out Problem)
   is
      Digits_From : constant Positive := (if Raw'Length > 0 and then Raw (Raw'First) = '-' then Raw'First + 1
                                          else Raw'First);
   begin
      Value := Fallback;
      if not Present then
         return;
      elsif Raw'Last - Digits_From + 1 not in 1 .. 9 or else not All_Digits (Raw (Digits_From .. Raw'Last)) then
         Add_Field (P, Name, "must be an integer");
         return;
      end if;
      Value := Integer'Value (Raw);
      if Value not in Low .. High then
         Add_Field (P, Name, "must be between " & Image (Low) & " and " & Image (High));
         Value := Fallback;
      end if;
   end Int_Param;

   procedure Item_Id (Raw : String; Id : out Natural; P : in out Problem) is
   begin
      Id := (if Raw'Length in 1 .. 9 and then All_Digits (Raw) then Natural'Value (Raw) else 0);
      if Id < 1 then
         Add_Field (P, "id", "must be a positive integer");
      end if;
   end Item_Id;

   procedure Item_Body
     (Raw : String; Name : out Unbounded_String; Tags : out Golden.Stores.String_Vectors.Vector;
      P : in out Problem)
   is
      use GNATCOLL.JSON;
      Parsed : constant Read_Result := Read (Raw);
   begin
      Name := Null_Unbounded_String;
      Tags.Clear;
      if not Parsed.Success then
         Add_Field (P, "body", "malformed JSON");
         return;
      elsif Kind (Parsed.Value) /= JSON_Object_Type then
         Add_Field (P, "body", "must be a JSON object");
         return;
      end if;
      declare
         Doc       : constant JSON_Value := Parsed.Value;
         Name_V    : constant JSON_Value := (if Doc.Has_Field ("name") then Doc.Get ("name") else JSON_Null);
         Tags_V    : constant JSON_Value := (if Doc.Has_Field ("tags") then Doc.Get ("tags") else JSON_Null);
         Name_Good : constant Boolean := Kind (Name_V) = JSON_String_Type
           and then Char_Length (String'(Name_V.Get)) in 1 .. 64;
         Tags_Good : Boolean := Kind (Tags_V) in JSON_Null_Type | JSON_Array_Type;
      begin
         if Kind (Tags_V) = JSON_Array_Type then
            declare
               Arr : constant JSON_Array := Tags_V.Get;
            begin
               Tags_Good := Length (Arr) <= 5 and then (for all I in 1 .. Length (Arr) =>
                                                          Kind (Get (Arr, I)) = JSON_String_Type);
               if Tags_Good then
                  for I in 1 .. Length (Arr) loop
                     Tags.Append (String'(Get (Arr, I).Get));
                  end loop;
               end if;
            end;
         end if;
         if not Name_Good then
            Add_Field (P, "name", "must be a string of 1-64 characters");
         end if;
         if not Tags_Good then
            Add_Field (P, "tags", "must be a list of at most 5 strings");
         end if;
         if Name_Good then
            Name := To_Unbounded_String (String'(Name_V.Get));
         end if;
      end;
   end Item_Body;

   function Char_Length (S : String) return Natural is
      Count : Natural := 0;
   begin
      --  every byte but a UTF-8 continuation byte starts a character (a loop: GNAT 14.2 crashes on 'Reduce over a
      --  filtered aggregate here)
      for C of S loop
         if Character'Pos (C) not in 16#80# .. 16#BF# then
            Count := Count + 1;
         end if;
      end loop;
      return Count;
   end Char_Length;

   function Item_Json (I : Golden.Stores.Item) return String is
      Tags : Unbounded_String;
   begin
      for T of I.Tags loop
         Append (Tags, (if Length (Tags) > 0 then "," else "") & Json_String (T));
      end loop;
      return "{""id"":" & Image (I.Id) & ",""name"":" & Json_String (To_String (I.Name)) & ",""tags"":["
        & To_String (Tags) & "]}";
   end Item_Json;

end Golden.Http;
