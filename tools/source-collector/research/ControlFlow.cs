using System;
using System.Collections.Generic;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;
using Body = Mono.Cecil.Cil.MethodBody;

namespace DDResearch;

internal sealed class ControlFlow
{
    private sealed class Node
    {
        internal readonly Instruction[] Code;
        internal readonly int End;
        internal int Start => Code[0].Offset;
        internal readonly HashSet<int> Reads = new(), Writes = new(), Addresses = new(), LiveIn = new(), LiveOut = new();
        internal int Required, Net;
        internal int? Depth, Exit;
        internal Node(Instruction[] code, int end) { Code = code; End = end; }
    }

    private readonly Body body;
    private readonly Node[] nodes;
    private readonly Dictionary<int, Node> byStart;
    private readonly Dictionary<int, Edge[]> exits;
    private readonly Dictionary<int, (int? Before, int? After)> heights = new();
    private readonly Dictionary<int, Origin[]> origins = new();
    private static readonly Origin Unknown = new(OriginKind.Unknown, null, null);
    internal readonly Edge[] Edges;
    internal readonly Handler[] Handlers;
    internal StackState Stack { get; private set; }
    internal int? Peak { get; private set; }
    internal int UnknownTransitions { get; }

    internal ControlFlow(Body body, IEnumerable<int> boundaries)
    {
        this.body = body;
        var starts = new HashSet<int>(boundaries) { 0 };
        Handlers = body.ExceptionHandlers.Select(h => new Handler(Offset(h.TryStart), Offset(h.TryEnd),
            Offset(h.HandlerStart), Offset(h.HandlerEnd), h.FilterStart?.Offset, h.HandlerType.ToString())).ToArray();
        foreach (var handler in Handlers)
        {
            starts.UnionWith(new[] { handler.TryStart, handler.TryEnd, handler.HandlerStart, handler.HandlerEnd });
            if (handler.FilterStart is int filter) starts.Add(filter);
        }
        foreach (var i in body.Instructions)
        {
            if (i.Operand is Instruction target) starts.Add(target.Offset);
            else if (i.Operand is Instruction[] targets) starts.UnionWith(targets.Select(t => t.Offset));
            if (Terminal(i) && i.Next != null) starts.Add(i.Next.Offset);
        }
        var groups = new List<Node>();
        var current = new List<Instruction>();
        foreach (var i in body.Instructions)
        {
            if (starts.Contains(i.Offset) && current.Count > 0)
            {
                groups.Add(new Node(current.ToArray(), i.Offset));
                current.Clear();
            }
            current.Add(i);
        }
        if (current.Count > 0) groups.Add(new Node(current.ToArray(), body.CodeSize));
        nodes = groups.ToArray();
        byStart = nodes.ToDictionary(n => n.Start);
        exits = nodes.ToDictionary(n => n.Start, n => Outgoing(n).ToArray());
        Edges = nodes.SelectMany(n => exits[n.Start]).ToArray();
        int unknown = 0;
        foreach (var n in nodes)
        {
            foreach (var i in n.Code)
            {
                if (StackMovement(i) is (int pop, int push))
                {
                    n.Required = Math.Max(n.Required, pop - n.Net);
                    n.Net += push - pop;
                }
                else unknown++;
                if (Local(i) is (int local, bool written, bool address))
                {
                    if (written) n.Writes.Add(local);
                    else if (!n.Writes.Contains(local)) n.Reads.Add(local);
                    if (address) n.Addresses.Add(local);
                }
            }
        }
        UnknownTransitions = unknown;
        if (nodes.Length <= Analyzer.MaxBlocks && Edges.Length <= Analyzer.MaxEdges)
        {
            PropagateStack();
            CalculateLiveness();
            TrackValues();
        }
    }

    internal Block[] Blocks => nodes.Select(n => new Block(n.Start, n.End, n.Depth, n.Exit, n.Required, n.Net,
        Sorted(n.Reads), Sorted(n.Writes), Sorted(n.Addresses), Sorted(n.LiveIn), Sorted(n.LiveOut))).ToArray();

    internal (int? Before, int? After) Heights(int offset) => heights.TryGetValue(offset, out var value) ? value : (null, null);
    internal Origin[]? Inputs(int offset) => origins.TryGetValue(offset, out var value) ? value : null;
    private int Offset(Instruction? instruction) => instruction?.Offset ?? body.CodeSize;
    private static int[] Sorted(IEnumerable<int> values) => values.Distinct().OrderBy(x => x).ToArray();

    private static bool Terminal(Instruction i) => i.OpCode.FlowControl is
        FlowControl.Branch or FlowControl.Cond_Branch or FlowControl.Return or FlowControl.Throw || i.OpCode.Code == Code.Jmp;

    private static IEnumerable<Edge> Outgoing(Node node)
    {
        var i = node.Code[^1];
        var predicate = Condition(i);
        Edge To(EdgeKind kind, int? offset = null, int? index = null) =>
            new(node.Start, i.Offset, offset, kind, index, predicate.Test, predicate.UnsignedOrUnordered);
        if (i.Operand is Instruction[] targets)
        {
            for (int index = 0; index < targets.Length; index++) yield return To(EdgeKind.SwitchCase, targets[index].Offset, index);
            yield return To(EdgeKind.SwitchDefault, i.Next?.Offset);
        }
        else if (i.OpCode.FlowControl == FlowControl.Cond_Branch && i.Operand is Instruction branch)
        {
            yield return To(EdgeKind.Taken, branch.Offset);
            yield return To(EdgeKind.NotTaken, i.Next?.Offset);
        }
        else if (i.Operand is Instruction target)
            yield return To(i.OpCode.Code is Code.Leave or Code.Leave_S ? EdgeKind.Leave : EdgeKind.Branch, target.Offset);
        else if (i.OpCode.Code == Code.Ret) yield return To(EdgeKind.Return);
        else if (i.OpCode.FlowControl == FlowControl.Throw) yield return To(EdgeKind.Throw);
        else if (Terminal(i) || i.Next == null) yield return To(EdgeKind.Indirect);
        else yield return To(EdgeKind.FallThrough, i.Next.Offset);
    }

    private static (Decision Test, bool UnsignedOrUnordered) Condition(Instruction i)
    {
        Code code = i.OpCode.Code;
        Decision test = code switch
        {
            Code.Brtrue or Code.Brtrue_S => Decision.TrueOrNonZero,
            Code.Brfalse or Code.Brfalse_S => Decision.FalseOrZero,
            Code.Beq or Code.Beq_S => Decision.Equal,
            Code.Bne_Un or Code.Bne_Un_S => Decision.NotEqual,
            Code.Bgt or Code.Bgt_S or Code.Bgt_Un or Code.Bgt_Un_S => Decision.Greater,
            Code.Bge or Code.Bge_S or Code.Bge_Un or Code.Bge_Un_S => Decision.GreaterOrEqual,
            Code.Blt or Code.Blt_S or Code.Blt_Un or Code.Blt_Un_S => Decision.Less,
            Code.Ble or Code.Ble_S or Code.Ble_Un or Code.Ble_Un_S => Decision.LessOrEqual,
            Code.Switch => Decision.SwitchIndex,
            _ => i.OpCode.FlowControl == FlowControl.Cond_Branch ? Decision.Unknown : Decision.Always
        };
        bool unordered = code is Code.Bne_Un or Code.Bne_Un_S or Code.Bgt_Un or Code.Bgt_Un_S or Code.Bge_Un or Code.Bge_Un_S or
            Code.Blt_Un or Code.Blt_Un_S or Code.Ble_Un or Code.Ble_Un_S;
        return (test, unordered);
    }

    private static (int, bool, bool)? Local(Instruction i)
    {
        switch (i.OpCode.Code)
        {
            case Code.Ldloc_0: return (0, false, false);
            case Code.Ldloc_1: return (1, false, false);
            case Code.Ldloc_2: return (2, false, false);
            case Code.Ldloc_3: return (3, false, false);
            case Code.Stloc_0: return (0, true, false);
            case Code.Stloc_1: return (1, true, false);
            case Code.Stloc_2: return (2, true, false);
            case Code.Stloc_3: return (3, true, false);
            case Code.Ldloc:
            case Code.Ldloc_S: return (((VariableDefinition)i.Operand).Index, false, false);
            case Code.Stloc:
            case Code.Stloc_S: return (((VariableDefinition)i.Operand).Index, true, false);
            case Code.Ldloca:
            case Code.Ldloca_S: return (((VariableDefinition)i.Operand).Index, false, true);
            default: return null;
        }
    }

    private (int, int)? StackMovement(Instruction i)
    {
        if (i.OpCode.Code == Code.Ret) return (body.Method.ReturnType.MetadataType == MetadataType.Void ? 0 : 1, 0);
        if (i.OpCode.Code == Code.Jmp) return null;
        if (i.OpCode.Code is Code.Leave or Code.Leave_S) return (0, 0); // Flow edge clears the evaluation stack.
        if (i.OpCode.FlowControl == FlowControl.Call)
        {
            if (i.Operand is not IMethodSignature call) return null;
            bool creates = i.OpCode.Code == Code.Newobj;
            int args = call.Parameters.Count + (!creates && call.HasThis ? 1 : 0) + (i.OpCode.Code == Code.Calli ? 1 : 0);
            return (args, creates || call.ReturnType.MetadataType != MetadataType.Void ? 1 : 0);
        }
        // Fixed Cecil behaviours consist of 0, or underscore-separated stack slots.
        int pop = Slots(i.OpCode.StackBehaviourPop.ToString(), "Pop");
        int push = Slots(i.OpCode.StackBehaviourPush.ToString(), "Push");
        return pop < 0 || push < 0 ? null : (pop, push);
    }

    private static int Slots(string value, string prefix)
    {
        if (value == prefix + "0") return 0;
        return value != "PopAll" && value.StartsWith(prefix, StringComparison.Ordinal) ? 1 + value.Count(c => c == '_') : -1;
    }

    private void PropagateStack()
    {
        var queue = new Queue<Node>();
        bool conflict = false;
        int maximum = 0;
        Add(0, 0);
        foreach (var h in Handlers)
        {
            Add(h.HandlerStart, h.Kind is "Catch" or "Filter" ? 1 : 0);
            if (h.FilterStart is int filter) Add(filter, 1);
        }
        while (queue.TryDequeue(out var node))
        {
            int? depth = node.Depth;
            foreach (var i in node.Code)
            {
                int? before = depth;
                if (depth.HasValue && StackMovement(i) is (int pop, int push))
                {
                    if (depth.Value < pop) { conflict = true; depth = null; }
                    else
                    {
                        depth = i.OpCode.Code is Code.Leave or Code.Leave_S ? 0 : depth + push - pop;
                        maximum = Math.Max(maximum, Math.Max(before!.Value, depth.Value));
                    }
                }
                else depth = null;
                heights[i.Offset] = (before, depth);
            }
            node.Exit = depth;
            foreach (var edge in exits[node.Start])
            {
                if (edge.Kind is EdgeKind.Return or EdgeKind.Throw && depth.GetValueOrDefault() != 0) conflict = true;
                if (edge.To is int target && depth is int known) Add(target, known);
            }
        }
        if (maximum > body.MaxStackSize) conflict = true;
        bool partial = UnknownTransitions > 0 || Handlers.Length > 0 ||
            nodes.Any(n => n.Depth == null || n.Exit == null) || Edges.Any(e => e.Kind == EdgeKind.Indirect);
        Stack = conflict ? StackState.Conflict : partial ? StackState.Partial : StackState.ProvedHeight;
        if (!conflict) Peak = maximum;

        void Add(int offset, int depth)
        {
            if (!byStart.TryGetValue(offset, out var n)) { conflict = true; return; }
            if (n.Depth == null) { n.Depth = depth; queue.Enqueue(n); }
            else if (n.Depth != depth) conflict = true;
        }
    }

    private void TrackValues()
    {
        if (Stack == StackState.Conflict || Peak > 128) return;
        var addressTaken = nodes.SelectMany(n => n.Addresses).ToHashSet();
        var states = new Dictionary<int, (Origin[] Stack, Origin[] Locals)>();
        var pending = new Queue<int>();
        var scheduled = new HashSet<int>();
        Origin[] EmptyLocals() => Enumerable.Repeat(Unknown, body.Variables.Count).ToArray();
        Merge(0, Array.Empty<Origin>(), EmptyLocals());
        // Exception flows may originate at any instruction in a try block.
        foreach (var h in Handlers)
        {
            Merge(h.HandlerStart, h.Kind is "Catch" or "Filter" ? new[] { new Origin(OriginKind.Exception, null, null) } : Array.Empty<Origin>(), EmptyLocals());
            if (h.FilterStart is int filter) Merge(filter, new[] { new Origin(OriginKind.Exception, null, null) }, EmptyLocals());
        }
        while (pending.TryDequeue(out int start))
        {
            scheduled.Remove(start);
            var (initial, entryLocals) = states[start];
            var stack = initial.ToList();
            var locals = (Origin[])entryLocals.Clone();
            bool valid = true;
            foreach (var i in byStart[start].Code)
            {
                if (StackMovement(i) is not (int pop, int push) || stack.Count < pop)
                {
                    valid = false;
                    break;
                }
                var arguments = stack.Skip(stack.Count - pop).ToArray();
                if (pop <= 16) origins[i.Offset] = arguments;
                stack.RemoveRange(stack.Count - pop, pop);
                Origin value = Unknown;
                if (Local(i) is (int local, bool written, bool address))
                {
                    if (address) value = new Origin(OriginKind.LocalAddress, i.Offset, local);
                    else if (written) locals[local] = arguments[0];
                    else if (!addressTaken.Contains(local)) value = locals[local];
                }
                else if (i.OpCode.Code == Code.Dup)
                {
                    stack.Add(arguments[0]);
                    stack.Add(arguments[0]);
                    continue;
                }
                else if (Argument(i) is int arg)
                    value = new Origin(body.Method.HasThis && arg == 0 ? OriginKind.This : OriginKind.Argument, i.Offset, arg);
                else if (i.OpCode.Code is Code.Castclass or Code.Isinst or Code.Box or Code.Unbox_Any)
                    value = arguments[0];
                else if ((i.Operand is IMethodSignature && i.OpCode.FlowControl == FlowControl.Call) || i.OpCode.Code == Code.Newobj)
                    value = new Origin(OriginKind.CallResult, i.Offset, null);
                else if (i.Operand is FieldReference && i.OpCode.Code is Code.Ldfld or Code.Ldsfld)
                    value = new Origin(OriginKind.FieldValue, i.Offset, null);
                else if (i.OpCode.Code.ToString().StartsWith("Ldc_", StringComparison.Ordinal) ||
                    i.OpCode.Code is Code.Ldnull or Code.Ldstr)
                    value = new Origin(OriginKind.Literal, null, null);

                // Once an address leaves the stack it may be used for writes unknown to this analysis.
                foreach (var escaped in arguments.Where(a => a.Kind == OriginKind.LocalAddress))
                    locals[escaped.Index!.Value] = Unknown;
                if (i.OpCode.Code is Code.Leave or Code.Leave_S) stack.Clear();
                for (int j = 0; j < push; j++) stack.Add(value);
            }
            if (!valid) continue;
            foreach (var edge in exits[start])
                if (edge.To is int target) Merge(target, stack.ToArray(), edge.Kind == EdgeKind.Leave && Handlers.Length > 0 ? EmptyLocals() : locals);
        }

        void Merge(int target, Origin[] stack, Origin[] locals)
        {
            if (byStart[target].Depth != stack.Length) return;
            if (!states.TryGetValue(target, out var old))
            {
                states.Add(target, ((Origin[])stack.Clone(), (Origin[])locals.Clone()));
                if (scheduled.Add(target)) pending.Enqueue(target);
                return;
            }
            bool changed = Collapse(old.Stack, stack) | Collapse(old.Locals, locals);
            if (changed && scheduled.Add(target)) pending.Enqueue(target);
        }

        static bool Collapse(Origin[] old, Origin[] next)
        {
            bool changed = false;
            for (int i = 0; i < old.Length; i++)
            {
                if (old[i] == Unknown || old[i] == next[i]) continue;
                old[i] = Unknown;
                changed = true;
            }
            return changed;
        }
    }

    private int? Argument(Instruction i) => i.OpCode.Code switch
    {
        Code.Ldarg_0 => 0, Code.Ldarg_1 => 1, Code.Ldarg_2 => 2, Code.Ldarg_3 => 3,
        Code.Ldarg or Code.Ldarg_S => ((ParameterDefinition)i.Operand).Index + (body.Method.HasThis ? 1 : 0),
        _ => null
    };

    private void CalculateLiveness()
    {
        bool changed;
        do
        {
            changed = false;
            foreach (var node in nodes.Reverse())
            {
                int previous = node.LiveIn.Count + node.LiveOut.Count;
                foreach (var e in exits[node.Start])
                    if (e.To is int target) node.LiveOut.UnionWith(byStart[target].LiveIn);
                node.LiveIn.UnionWith(node.Reads);
                node.LiveIn.UnionWith(node.LiveOut.Except(node.Writes));
                changed |= previous != node.LiveIn.Count + node.LiveOut.Count;
            }
        } while (changed);
    }

    internal Region Region(string name, int start, int end, Event[] events)
    {
        bool Inside(int offset) => offset >= start && offset < end;
        Edge[] entries = Edges.Where(e => !Inside(e.From) && e.To is int target && Inside(target)).ToArray();
        Edge[] departures = Edges.Where(e => Inside(e.From) && (e.To == null || !Inside(e.To.Value))).ToArray();
        var entryOffsets = entries.Select(e => e.To!.Value).Concat(start == 0 ? new[] { 0 } : Array.Empty<int>());
        var writes = nodes.Where(n => Inside(n.Start)).SelectMany(n => n.Writes).ToHashSet();
        var liveAfter = departures.Where(e => e.To.HasValue).SelectMany(e => byStart[e.To!.Value].LiveIn);
        var entryReads = entryOffsets.SelectMany(n => byStart[n].LiveIn);
        bool hasHandlers = Handlers.Any(h => Overlaps(h.TryStart, h.TryEnd) || Overlaps(h.FilterStart ?? h.HandlerStart, h.HandlerEnd));
        return new Region(name, start, end, entries, departures, Sorted(entryReads), Sorted(liveAfter.Where(writes.Contains)),
            byStart[start].Depth, nodes.Single(n => n.End == end).Exit, hasHandlers,
            events.Where(e => Inside(e.At)).Select(e => e.Effect).Distinct().OrderBy(e => e).ToArray());

        bool Overlaps(int a, int b) => start < b && end > a;
    }
}
