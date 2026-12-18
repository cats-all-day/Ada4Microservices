--  Formally verified bounded, duplicate-free FIFO circular ring buffer for
--  waiting client slots (zero heap allocation, zero modulo arithmetic).

with PG_Pooler.Types; use PG_Pooler.Types;

package PG_Pooler.Queue
  with Pure, SPARK_Mode => On
is

   type Queue_Items is array (Queue_Index) of Client_Id;

   type Wait_Queue is record
      Capacity : Queue_Capacity := Max_Queue_Capacity;
      Head     : Queue_Index    := 1;
      Count    : Queue_Count    := 0;
      Items    : Queue_Items    := [others => 1];
   end record;

   function Slot_At
     (Head : Queue_Index;
      Pos  : Queue_Count;
      Cap  : Queue_Capacity) return Queue_Index
   is
     (if Head - 1 + Pos < Cap then Head + Pos else Head + Pos - Cap)
     with Pre  => Head <= Cap and then Pos < Cap,
          Post => Slot_At'Result <= Cap;

   function Element_At
     (Q   : Wait_Queue;
      Pos : Queue_Count) return Client_Id
   is (Q.Items (Slot_At (Q.Head, Pos, Q.Capacity)))
     with Pre => Q.Head <= Q.Capacity
                 and then Q.Count <= Q.Capacity
                 and then Pos < Q.Count;

   function Contains
     (Q      : Wait_Queue;
      Client : Client_Id) return Boolean
   is
     (for some Pos in 0 .. Q.Count - 1 => Element_At (Q, Pos) = Client)
     with Pre => Q.Head <= Q.Capacity and then Q.Count <= Q.Capacity;

   function No_Duplicates (Q : Wait_Queue) return Boolean is
     (for all I in 0 .. Q.Count - 1 =>
        (for all J in 0 .. Q.Count - 1 =>
           (if I /= J then Element_At (Q, I) /= Element_At (Q, J))))
     with Pre => Q.Head <= Q.Capacity and then Q.Count <= Q.Capacity;

   function Is_Valid (Q : Wait_Queue) return Boolean is
     (Q.Head <= Q.Capacity
      and then Q.Count <= Q.Capacity
      and then No_Duplicates (Q));

   function Is_Empty (Q : Wait_Queue) return Boolean is
     (Q.Count = 0);

   function Is_Full (Q : Wait_Queue) return Boolean is
     (Q.Count = Q.Capacity);

   procedure Initialize
     (Q        : out Wait_Queue;
      Capacity : Queue_Capacity)
     with Post => Is_Valid (Q)
                  and then Q.Capacity = Capacity
                  and then Q.Count = 0;

   procedure Enqueue
     (Q        : in out Wait_Queue;
      Client   : Client_Id;
      Enqueued : out Boolean)
     with Pre  => Is_Valid (Q) and then not Contains (Q, Client),
          Post => Is_Valid (Q)
                  and then Q.Capacity = Q'Old.Capacity
                  and then
                    (if Q'Old.Count = Q'Old.Capacity then
                       not Enqueued and then Q = Q'Old
                     else
                       Enqueued
                       and then Q.Count = Q'Old.Count + 1
                       and then Element_At (Q, Q'Old.Count) = Client
                       and then Contains (Q, Client)
                       and then
                         (for all C in Client_Id =>
                            (if C /= Client then
                               Contains (Q, C) = Contains (Q'Old, C)))
                       and then
                         (for all Pos in 0 .. Q'Old.Count - 1 =>
                            Element_At (Q, Pos) = Element_At (Q'Old, Pos)));

   procedure Dequeue
     (Q      : in out Wait_Queue;
      Client : out Client_Id;
      Found  : out Boolean)
     with Pre  => Is_Valid (Q),
          Post => Is_Valid (Q)
                  and then Q.Capacity = Q'Old.Capacity
                  and then
                    (if Q'Old.Count = 0 then
                       not Found and then Q = Q'Old
                     else
                       Found
                       and then Q.Count = Q'Old.Count - 1
                       and then Client = Element_At (Q'Old, 0)
                       and then not Contains (Q, Client)
                       and then
                         (for all C in Client_Id =>
                            (if C /= Client then
                               Contains (Q, C) = Contains (Q'Old, C)))
                       and then
                         (for all Pos in 0 .. Q.Count - 1 =>
                            Element_At (Q, Pos) =
                              Element_At (Q'Old, Pos + 1)));

   procedure Remove
     (Q           : in out Wait_Queue;
      Client      : Client_Id;
      Removed     : out Boolean;
      Removed_Pos : out Queue_Count)
     with Pre  => Is_Valid (Q),
          Post => Is_Valid (Q)
                  and then Q.Capacity = Q'Old.Capacity
                  and then not Contains (Q, Client)
                  and then
                    (for all C in Client_Id =>
                       (if C /= Client then
                          Contains (Q, C) = Contains (Q'Old, C)))
                  and then
                    (if Contains (Q'Old, Client) then
                       Removed
                       and then Removed_Pos < Q'Old.Count
                       and then Element_At (Q'Old, Removed_Pos) = Client
                       and then Q.Count = Q'Old.Count - 1
                       and then
                         (for all Pos in 0 .. Removed_Pos - 1 =>
                            Element_At (Q, Pos) = Element_At (Q'Old, Pos))
                       and then
                         (for all Pos in Removed_Pos .. Q.Count - 1 =>
                            Element_At (Q, Pos) =
                              Element_At (Q'Old, Pos + 1))
                     else
                       not Removed
                       and then Removed_Pos = 0
                       and then Q = Q'Old);

end PG_Pooler.Queue;
