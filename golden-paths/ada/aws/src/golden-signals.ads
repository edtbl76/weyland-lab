--  C8: SIGTERM, caught. The handler only records it; the main program waits on Wait, then drains.
with Ada.Interrupts.Names;
with System;

package Golden.Signals is

   protected Stop with Interrupt_Priority => System.Interrupt_Priority'Last is
      procedure Handle with Attach_Handler => Ada.Interrupts.Names.SIGTERM;
      entry Wait;
   private
      Stopped : Boolean := False;
   end Stop;

end Golden.Signals;
