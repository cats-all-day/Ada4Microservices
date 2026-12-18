--  Implementation of PG_Pooler.Queue bounded FIFO ring buffer.

package body PG_Pooler.Queue
  with SPARK_Mode => On
is

   procedure Initialize
     (Q        : out Wait_Queue;
      Capacity : Queue_Capacity)
   is
   begin
      Q := (Capacity => Capacity,
            Head     => 1,
            Count    => 0,
            Items    => [others => 1]);
   end Initialize;

   procedure Enqueue
     (Q        : in out Wait_Queue;
      Client   : Client_Id;
      Enqueued : out Boolean)
   is
      Old_Q     : constant Wait_Queue := Q with Ghost;
      Tail_Slot : Queue_Index;
   begin
      if Q.Count = Q.Capacity then
         Enqueued := False;
         return;
      end if;

      Tail_Slot := Slot_At (Q.Head, Q.Count, Q.Capacity);
      Q.Items (Tail_Slot) := Client;
      Q.Count := Q.Count + 1;
      Enqueued := True;

      pragma Assert
        (for all Pos in 0 .. Old_Q.Count - 1 =>
           Element_At (Q, Pos) = Element_At (Old_Q, Pos));
      pragma Assert
        (for all C in Client_Id =>
           (if C /= Client then
              Contains (Q, C) = Contains (Old_Q, C)));
   end Enqueue;

   procedure Dequeue
     (Q      : in out Wait_Queue;
      Client : out Client_Id;
      Found  : out Boolean)
   is
      Old_Q : constant Wait_Queue := Q with Ghost;
   begin
      if Q.Count = 0 then
         Client := Client_Id'First;
         Found  := False;
         return;
      end if;

      Client := Element_At (Q, 0);
      Q.Head := (if Q.Head < Q.Capacity then Q.Head + 1 else 1);
      Q.Count := Q.Count - 1;
      Found := True;

      pragma Assert
        (for all Pos in 0 .. Q.Count - 1 =>
           Slot_At (Q.Head, Pos, Q.Capacity) =
             Slot_At (Old_Q.Head, Pos + 1, Q.Capacity));
      pragma Assert
        (for all Pos in 0 .. Q.Count - 1 =>
           Element_At (Q, Pos) = Element_At (Old_Q, Pos + 1));
      pragma Assert
        (for all C in Client_Id =>
           (if C /= Client then
              Contains (Q, C) = Contains (Old_Q, C)));
   end Dequeue;

   procedure Remove
     (Q           : in out Wait_Queue;
      Client      : Client_Id;
      Removed     : out Boolean;
      Removed_Pos : out Queue_Count)
   is
      Old_Q     : constant Wait_Queue := Q with Ghost;
      Found_Pos : Queue_Count := 0;
      Is_Found  : Boolean     := False;
   begin
      for Pos in 0 .. Q.Count - 1 loop
         if Element_At (Q, Pos) = Client then
            Found_Pos := Pos;
            Is_Found  := True;
            exit;
         end if;
         pragma Loop_Invariant
           (for all J in 0 .. Pos => Element_At (Q, J) /= Client);
      end loop;

      if not Is_Found then
         Removed     := False;
         Removed_Pos := 0;
         return;
      end if;

      if Found_Pos + 1 < Q.Count then
         for Pos in Found_Pos .. Q.Count - 2 loop
            pragma Assert
              (for all J in 0 .. Q.Count - 1 =>
                 (if J /= Pos then
                    Slot_At (Q.Head, J, Q.Capacity) /=
                      Slot_At (Q.Head, Pos, Q.Capacity)));

            Q.Items (Slot_At (Q.Head, Pos, Q.Capacity)) :=
              Q.Items (Slot_At (Q.Head, Pos + 1, Q.Capacity));

            pragma Loop_Invariant
              (for all J in 0 .. Found_Pos - 1 =>
                 Element_At (Q, J) = Element_At (Old_Q, J));
            pragma Loop_Invariant
              (for all J in Found_Pos .. Pos =>
                 Element_At (Q, J) = Element_At (Old_Q, J + 1));
            pragma Loop_Invariant
              (for all J in Pos + 1 .. Q.Count - 1 =>
                 Element_At (Q, J) = Element_At (Old_Q, J));
         end loop;
      end if;

      Q.Count     := Q.Count - 1;
      Removed     := True;
      Removed_Pos := Found_Pos;

      pragma Assert
        (for all Pos in 0 .. Found_Pos - 1 =>
           Element_At (Q, Pos) = Element_At (Old_Q, Pos));
      pragma Assert
        (for all Pos in Found_Pos .. Q.Count - 1 =>
           Element_At (Q, Pos) = Element_At (Old_Q, Pos + 1));
      pragma Assert
        (for all Pos in 0 .. Q.Count - 1 =>
           Element_At (Q, Pos) /= Element_At (Old_Q, Found_Pos));
      pragma Assert
        (for all I in 0 .. Q.Count - 1 =>
           (for all J in 0 .. Q.Count - 1 =>
              (if I /= J then
                 Element_At (Q, I) /= Element_At (Q, J))));
      pragma Assert
        (for all C in Client_Id =>
           (if C /= Client then
              Contains (Q, C) = Contains (Old_Q, C)));
   end Remove;

end PG_Pooler.Queue;
