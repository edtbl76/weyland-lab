package body Golden.Signals is

   protected body Stop is

      procedure Handle is
      begin
         Stopped := True;
      end Handle;

      entry Wait when Stopped is
      begin
         null;
      end Wait;

   end Stop;

end Golden.Signals;
