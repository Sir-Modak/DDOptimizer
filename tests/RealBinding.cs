using System;
using System.IO;
using System.Collections;
using System.Collections.Generic;
using System.Reflection;
using System.Runtime.Loader;
using Emit = System.Reflection.Emit;
using System.Linq;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class RealBinding
{
    private static int Main(string[] args)
    {
        try
        {
            Run(args);
            return 0;
        }
        catch (Exception ex)
        {
            var cause = ex.GetBaseException();
            Console.Error.WriteLine("Fixture failed: " + cause.GetType().Name +
                (cause is InvalidDataException || cause is InvalidOperationException ? " " + cause.Message : ""));
            return 1;
        }
    }

    private static void Run(string[] args)
    {
        using var game = AssemblyDefinition.ReadAssembly(args[0]);
        using var pe = new PEReader(File.OpenRead(args[0]));
        using var unity = AssemblyDefinition.ReadAssembly(args[1]);
        using var plugin = AssemblyDefinition.ReadAssembly(args[2]);
        var patch = plugin.MainModule.GetType("ThumbnailPatch");
        var menu = game.MainModule.GetType("DynamicDungeons.MainMenu.CampaignLoader");
        Require(menu != null && menu.BaseType != null && menu.BaseType.FullName == "UnityEngine.MonoBehaviour" &&
            menu.Methods.Any(m => m.Name == "Start" && !m.IsStatic && m.ReturnType.FullName == "System.Void" && m.Parameters.Count == 0),
            "DD main-menu controller binding changed.");
        var unityObject = unity.MainModule.GetType("UnityEngine.Object");
        Require(unityObject != null && unityObject.Methods.Any(m => m.Name == "FindObjectsOfType" && m.IsStatic &&
            m.ReturnType.FullName == "UnityEngine.Object[]" && m.Parameters.Count == 1 &&
            m.Parameters[0].ParameterType.FullName == "System.Type"),
            "Unity main-menu object discovery binding changed.");
        Require(plugin.MainModule.GetType("MainMenuGate") != null && plugin.MainModule.GetType("StatusOverlay") != null,
            "Compiled status lifecycle components are missing.");
        var type = game.MainModule.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl");
        var frame = type.Methods.Single(m => Signature(m, type.FullName, "ProcessFrame", "System.Void",
            "UnityEngine.Video.VideoPlayer", "System.Int64"));
        var code = frame.Body.Instructions.ToDictionary(i => i.Offset);
        var bytes = System.Reflection.Metadata.PEReaderExtensions.GetMethodBody(pe, frame.RVA).GetILBytes()!;
        string expectedHash = (string)patch.Fields.Single(f => f.Name == "FrameBodyHash").Constant;
        int expectedBytes = (int)patch.Fields.Single(f => f.Name == "FrameBodySize").Constant;
        string expectedHash13 = (string)patch.Fields.Single(f => f.Name == "FrameBodyHash13").Constant;
        string actualHash = Convert.ToHexString(SHA256.HashData(bytes));
        bool isVersion13 = actualHash == expectedHash13;
        Require(new[] { expectedHash, expectedHash13 }.Contains(actualHash) &&
            bytes.Length == expectedBytes &&
            frame.Body.ExceptionHandlers.Count == 0, "ProcessFrame identity changed.");
        Require(code[0xa8].Operand is MethodReference create &&
            Signature(create, "UnityEngine.Sprite", "Create", "UnityEngine.Sprite", "UnityEngine.Texture2D", "UnityEngine.Rect", "UnityEngine.Vector2") &&
            code[0xad].OpCode.Code == Code.Stfld && ((FieldReference)code[0xad].Operand).Name == "thumbnail" &&
            code.Values.Count(i => i.OpCode.Code == Code.Stfld && i.Operand is FieldReference f && f.Name == "thumbnail") == 1,
            "The original publication boundary changed.");

        Require(CallName(code[0xbe]) == "RemoveObject" && CallName(code[0xd7]) == "remove_frameReady" &&
            CallName(code[0xe9]) == "remove_prepareCompleted" && code[0xee].OpCode.Code == Code.Ldarg_0 &&
            ((FieldReference)code[0xef].Operand).Name == "refreshed" &&
            !code.Values.Any(i => i.Operand is Instruction target && (target.Offset == 0xee || target.Offset == 0xad)),
            "Pooled decoder hook no longer follows event detachment.");

        var release = patch.Methods.Single(m => m.Name == "ReleaseCpuCopy");
        Require(Signature(release, "ThumbnailPatch", "ReleaseCpuCopy", "UnityEngine.Sprite", "UnityEngine.Sprite") &&
            Calls(release).Any(m => Signature(m, "UnityEngine.Texture2D", "Apply", "System.Void", "System.Boolean", "System.Boolean")),
            "Compiled CPU helper does not match the publication stack or Unity API.");
        var decoder = patch.Methods.Single(m => m.Name == "ReleaseDecoder");
        Require(Signature(decoder, "ThumbnailPatch", "ReleaseDecoder", "System.Void", "UnityEngine.Video.VideoPlayer") &&
            Calls(decoder).Any(m => m.DeclaringType.FullName == "ThumbnailPatch" && m.Name == "StopDecoder") &&
            Calls(patch.Methods.Single(m => m.Name == "StopDecoder")).Any(m => m.Name == "ClearDecoder") &&
            Calls(patch.Methods.Single(m => m.Name == "ClearDecoder")).Any(m => Signature(m, "UnityEngine.Video.VideoPlayer", "Stop", "System.Void")),
            "Compiled decoder hook does not match the Unity API.");
        var dispose = type.Methods.Single(m => Signature(m, type.FullName, "Dispose", "System.Void", "System.Boolean"));
        var disposeBytes = System.Reflection.Metadata.PEReaderExtensions.GetMethodBody(pe, dispose.RVA).GetILBytes()!;
        var disposeHashes = new[] {
            (string)patch.Fields.Single(f => f.Name == "DisposeBodyHash").Constant,
            (string)patch.Fields.Single(f => f.Name == "DisposeBodyHash13").Constant
        };
        Require(disposeBytes.Length == 107 && disposeHashes.Contains(Convert.ToHexString(SHA256.HashData(disposeBytes))) &&
            Calls(dispose).Any(m => m.Name == "RemoveObject") &&
            Calls(patch.Methods.Single(m => m.Name == "BeforeDispose")).Where(m => m.DeclaringType.FullName == "UnityEngine.Video.VideoPlayer")
                .Select(m => m.Name).SequenceEqual(new[] { "remove_frameReady", "remove_prepareCompleted" }),
            "The dispose hook no longer detaches both callbacks before returning the player.");
        var allocate = patch.Methods.Single(m => m.Name == "AllocateTexture");
        Require(Signature(allocate, "ThumbnailPatch", "AllocateTexture", "UnityEngine.Texture2D",
            "System.Int32", "System.Int32", "UnityEngine.RenderTexture") && code[0xb].OpCode.Code == Code.Stloc_0 &&
            CallName(code[0xe]) == ".ctor" && CallName(code[0x3d]) == "Reinitialize" && CallName(code[0x6f]) == "Apply",
            "Direct allocation requires the original RenderTexture local and Apply boundary.");
        var constructor = type.Methods.Single(m => m.IsConstructor && !m.IsStatic);
        var tail = constructor.Body.Instructions.Reverse().Take(5).Reverse().ToArray();
        Require(tail[1].OpCode.Code == Code.Brfalse_S && ReferenceEquals(tail[1].Operand, tail[4]) &&
            CallName(tail[3]) == "GenerateThumbnail", "Video thumbnail preference no longer guards eager generation.");
        var createVideo = type.Methods.Single(m => m.Name == "CreateVideoThumbnail").Body.Instructions.ToDictionary(i => i.Offset);
        Require(createVideo[0x73].OpCode.Code == Code.Ldnull && createVideo[0x74].OpCode.Code == Code.Stloc_0 &&
            CallName(createVideo[0x81]) == "RemoveObject" && CallName(createVideo[0x9a]) == "remove_frameReady" &&
            CallName(createVideo[0xac]) == "remove_prepareCompleted", "Preparation failure cleanup boundary changed.");
        var row = game.MainModule.GetType("DynamicDungeons.FileHandling.DragableLoadedFile");
        var refresh = row.Methods.Single(m => m.Name == "OnRefresh");
        Require(CallName(refresh.Body.Instructions[refresh.Body.Instructions.Count - 2]) == "ForceRebuildLayoutImmediate" &&
            refresh.Body.Instructions.Last().OpCode.Code == Code.Ret &&
            row.Methods.Any(m => m.Name == "OnBeginDrag") &&
            Calls(plugin.MainModule.GetType("CatalogLayoutPatch").Methods.Single(m => m.Name == "Schedule"))
                .Any(m => m.Name == "MarkLayoutForRebuild"),
            "The original layout boundary is no longer the final refresh operation.");
        var loadedFile = game.MainModule.GetType("DynamicDungeons.FileHandling.LoadedFiles.LoadedFile");
        var getter = loadedFile.Methods.Single(m => m.Name == "get_Thumbnail");
        var consumers = game.MainModule.GetTypes().SelectMany(t => t.Methods).Where(m => m.HasBody)
            .SelectMany(m => Calls(m).Where(c => c.FullName == getter.FullName).Select(_ => m.DeclaringType.Name + "." + m.Name))
            .OrderBy(n => n).ToArray();
        Require(consumers.SequenceEqual(new[] { "BasePropInspector.Bind", "DragableLoadedFile.OnRefresh",
            "DragableLoadedFile.OnRefresh", "HoverMouseMenu.SetOverlay", "LoadedFilesVisualizer.CreateDragable",
            "LoadedFilesVisualizer.CreateDragable", "PropVideo.ShowFirstFramePlaceholder" }), "Video thumbnail consumers changed.");
        var prop = game.MainModule.GetType("DynamicDungeons.Props.PropVideo");
        Require(Calls(prop.Methods.Single(m => m.Name == "OnLoadedFileRefreshed")).Any(m => m.Name == "ShowFirstFramePlaceholder"),
            "The original scene callback must show the newly published placeholder.");
        var nativeGate = type.NestedTypes.Single(t => t.Name.StartsWith("<GenerateThumbnailSequentially>"));
        var gateOps = nativeGate.Methods.Single(m => m.Name == "MoveNext").Body.Instructions;
        Require(gateOps.Count(i => i.OpCode.Code == Code.Stsfld && i.Operand is FieldReference f &&
            f.Name == "thumbnailGenerationInProgress") == 2 &&
            gateOps.Any(i => CallName(i) == "CreateVideoThumbnail"), "Native coroutine gate or prepare call changed.");
        if (args.Length > 3) VerifyRuntimeBinding(args, type, row, game.MainModule, isVersion13);
        Require(unity.MainModule.GetType("UnityEngine.Texture2D").Methods.Any(m =>
            Signature(m, "UnityEngine.Texture2D", "Apply", "System.Void", "System.Boolean", "System.Boolean")),
            "Unity metadata is missing the texture API.");
    }

    private static void VerifyRuntimeBinding(string[] args, TypeDefinition video, TypeDefinition row,
        ModuleDefinition gameModule, bool isVersion13)
    {
        string managed = Path.GetDirectoryName(Path.GetFullPath(args[0]))!;
        string loader = Path.GetFullPath(args[3]);
        AssemblyLoadContext.Default.Resolving += (context, name) =>
        {
            foreach (string folder in new[] { managed, loader })
            {
                string path = Path.Combine(folder, name.Name + ".dll");
                if (File.Exists(path)) return context.LoadFromAssemblyPath(path);
            }
            return null;
        };
        var game = Assembly.LoadFrom(Path.GetFullPath(args[0]));
        var optimizer = Assembly.LoadFrom(Path.GetFullPath(args[2]));
        var harmony = Assembly.LoadFrom(Path.Combine(loader, "0Harmony.dll"));
        var code = harmony.GetType("HarmonyLib.CodeInstruction", true)!;
        var listType = typeof(List<>).MakeGenericType(code);
        var opcode = code.GetField("opcode")!;
        var labels = code.GetField("labels")!;
        var operand = code.GetField("operand")!;
        var lazy = optimizer.GetType("CatalogTexturePatch", true)!;
        var layout = optimizer.GetType("CatalogLayoutPatch", true)!;
        var methods = (IDictionary)lazy.GetMethod("Bind", BindingFlags.Static | BindingFlags.NonPublic)!
            .Invoke(null, new object[] { game, game.GetType(row.FullName, true)! })!;
        Require(methods.Count == 17 && methods.Values.Cast<MethodBase>().All(m => m.GetMethodBody() != null),
            "An original lazy binding is missing.");
        var opcodes = typeof(Emit.OpCodes).GetFields().Where(x => x.FieldType == typeof(Emit.OpCode))
            .Select(f => (Emit.OpCode)f.GetValue(null)!).ToDictionary(x => x.Name!);
        var labelSource = new Emit.DynamicMethod("BranchLabels", typeof(void), Type.EmptyTypes).GetILGenerator();

        IEnumerable CreateInstructions(MethodDefinition method)
        {
            var list = (IList)Activator.CreateInstance(listType)!;
            var targets = new Dictionary<Instruction, Emit.Label>();
            foreach (var instruction in method.Body.Instructions.Where(i => i.Operand is Instruction))
            {
                var target = (Instruction)instruction.Operand;
                if (!targets.ContainsKey(target)) targets.Add(target, labelSource.DefineLabel());
            }
            foreach (var instruction in method.Body.Instructions)
            {
                string name = instruction.OpCode.Name;
                if (instruction.OpCode.OperandType == OperandType.ShortInlineBrTarget) name = name[..^2];
                object? arg = instruction.Operand switch
                {
                    Instruction target => targets[target],
                    GenericInstanceMethod member => game.ManifestModule.ResolveMethod(member.MetadataToken.ToInt32()),
                    MethodReference member => game.ManifestModule.ResolveMethod(member.MetadataToken.ToInt32()),
                    FieldReference field => game.ManifestModule.ResolveField(field.MetadataToken.ToInt32()),
                    _ => instruction.Operand
                };
                var item = Activator.CreateInstance(code, new object?[] { opcodes[name], arg })!;
                if (targets.TryGetValue(instruction, out var label)) ((IList)labels.GetValue(item)!).Add(label);
                list.Add(item);
            }
            return list;
        }

        IEnumerable RunTranspiler(Type owner, string name, IEnumerable body) =>
            (IEnumerable)owner.GetMethod(name)!.Invoke(null, new object[] { body })!;
        bool HasCall(IEnumerable body, string name, int count) => body.Cast<object>()
            .Count(i => (Emit.OpCode)opcode.GetValue(i)! == Emit.OpCodes.Call && operand.GetValue(i) is MethodInfo m && m.Name == name) == count;

        var nativeLoad = gameModule.GetType("DynamicDungeons.FileHandling.OpenFileHandler").Methods
            .Single(m => m.Name == "Load" && m.Parameters.Count == 5);
        var handlerType = nativeLoad.DeclaringType;
        string[] names = { "Audio", "Sprite", "Video", "GameObject", "Animation", "Obj" };
        foreach (string name in names)
        {
            var handler = handlerType.Methods.Single(m => m.Name == "Handle" + name + "Loading" && m.Parameters.Count == 7);
            Require(handler.Parameters[5].ParameterType.FullName == nativeLoad.Parameters[1].ParameterType.FullName &&
                handler.Parameters[6].ParameterType.FullName == "System.Action",
                "Internal native callback signatures changed.");
            var closure = handlerType.NestedTypes.Single(t => t.Methods.Any(m => m.Name == "<Handle" + name + "Loading>b__0"));
            // Optional completion callbacks are either guarded notification calls
            // or forwarded to another exact native loader. The public Load
            // arguments remain untouched when absent.
            foreach (var m in new[] { handler }.Concat(closure.Methods.Where(m => m.HasBody)))
            {
                var instructions = m.Body.Instructions;
                foreach (var ins in instructions.Where(i => i.OpCode.Code == Code.Ldfld && i.Operand is FieldReference field &&
                    (field.Name == "onLoadFinished" || field.Name == "onLoadUnableToFinish")))
                {
                    int at = instructions.IndexOf(ins);
                    var next = instructions[at + 1];
                    bool guarded = next.OpCode.Code == Code.Dup &&
                        (instructions[at + 2].OpCode.Code == Code.Brtrue || instructions[at + 2].OpCode.Code == Code.Brtrue_S);
                    bool forwarded = instructions.Skip(at + 1).Take(9).Any(i => i.Operand is MethodReference call &&
                        (call.Name == "HandleVideoLoading" || call.DeclaringType.FullName == "DynamicDungeons.FileHandling.FileHandler"));
                    Require(guarded || forwarded, "An optional native callback controls a non-notification branch.");
                }
            }
        }
        if (!isVersion13)
        {
            // The exact original null result is an existing, not-newer sprite,
            // not an image decoder error. No other null-return boundary is allowed.
            var spriteCreate = handlerType.Methods.Single(m => m.Name == "CreateOrUpdateLoadedSprite" && m.Parameters.Count == 4);
            var spriteInstructions = spriteCreate.Body.Instructions;
            var nullReturns = spriteInstructions.Where(i => i.OpCode.Code == Code.Ret && i.Previous.OpCode.Code == Code.Ldnull).ToArray();
            Require(nullReturns.Length == 1 && nullReturns[0].Offset == 162 &&
                spriteInstructions.Count(i => CallName(i) == "op_GreaterThan") == 2 &&
                spriteInstructions.Any(i => i.Offset == 90 && i.Operand is Instruction target && target.Offset == 161) &&
                spriteInstructions.Any(i => i.Offset == 17 && i.Operand is Instruction absent && absent.Offset == 163),
                "Native duplicate-current sprite branch changed.");
            var spriteClosure = handlerType.NestedTypes.Single(t => t.Methods.Any(m => m.Name == "<HandleSpriteLoading>b__0"));
            var spriteCompletion = spriteClosure.Methods.Single(m => m.Name == "<HandleSpriteLoading>b__0");
            var spriteReturn = spriteCreate.ReturnType.Resolve();
            Require(spriteClosure.Fields.Any(f => f.Name == "fileInfo" && f.FieldType.FullName == "System.IO.FileInfo") &&
                spriteClosure.Fields.Any(f => f.Name == "onLoadUnableToFinish" && f.FieldType.FullName == "System.Action") &&
                spriteReturn.BaseType.FullName.Contains("UnityEngine.Sprite") &&
                spriteReturn.BaseType.Resolve().Properties.Any(p => p.Name == "Asset" && p.GetMethod != null),
                "Native sprite cache evidence fields changed.");
            Require(HasCall(RunTranspiler(lazy, "ObserveSpriteCompletion", CreateInstructions(spriteCompletion)), "ObserveSpriteResult", 1),
                "Native sprite result observation could not be bound.");
            var fileHandler = gameModule.GetType("DynamicDungeons.FileHandling.FileHandler");
            var textureIterator = fileHandler.NestedTypes.Single(t => t.Name == "<LoadTexture>d__5");
            var textureMoveNext = textureIterator.Methods.Single(m => m.Name == "MoveNext");
            var textureOps = textureMoveNext.Body.Instructions;
            Require(textureOps.Count(i => CallName(i) == "get_error") == 2 &&
                textureOps.Any(i => i.Offset == 187 && i.Operand is Instruction target && target.Offset == 239) &&
                textureIterator.Fields.Any(f => f.Name == "onLoadFailed" && f.FieldType.FullName == "System.Action") &&
                textureIterator.Fields.Any(f => f.Name == "<loader>5__2" &&
                    f.FieldType.FullName == "UnityEngine.Networking.UnityWebRequest"),
                "Native texture error decision changed.");
            var loadImage = fileHandler.Methods.Single(m => m.Name == "LoadImage" && m.Parameters.Count == 3);
            var forward = loadImage.Body.Instructions.Single(i => CallName(i) == "LoadTexture");
            Require(forward.Previous.OpCode.Code == Code.Ldarg_2 &&
                HasCall(RunTranspiler(lazy, "ObserveTextureRequest", CreateInstructions(textureMoveNext)), "ObserveTextureError", 1),
                "Native texture error callback forwarding or observation changed.");
            var preloadCalls = gameModule.GetTypes().SelectMany(t => t.Methods).Where(m => m.HasBody)
                .SelectMany(m => m.Body.Instructions.Where(i => i.Operand is MethodReference call && call.FullName == nativeLoad.FullName)
                    .Select(i => new { Method = m, Instruction = i })).ToArray();
            Require(preloadCalls.Any(x => x.Method.DeclaringType.FullName.Contains("LoadAssetsInCurrentSaveFile") &&
                x.Instruction.Previous.OpCode.Code == Code.Ldnull &&
                x.Instruction.Previous.Previous.OpCode.Code == Code.Ldnull &&
                x.Instruction.Previous.Previous.Previous.Previous.OpCode.Code == Code.Ldnull),
                "Native campaign preload no longer uses three absent callbacks.");
        }
        var nativeReturns = nativeLoad.Body.Instructions.Where(i => i.OpCode.Code == Code.Ret).ToArray();
        Require(nativeLoad.Body.ExceptionHandlers.Count == 0 &&
            nativeReturns.Select(i => i.Offset).SequenceEqual(isVersion13
                ? new[] { 69, 110, 116, 153, 159, 204, 325, 381, 437, 493, 549, 605, 661, 735 }
                : new[] { 29, 65, 138, 166, 194, 222, 250, 278, 306, 380 }),
            "Original native load outcome boundaries changed.");
        var loadBody = CreateInstructions(nativeLoad);
        Require(HasCall(RunTranspiler(lazy, "ObserveLoadExits", loadBody), "ObserveNativeLoadExit", isVersion13 ? 7 : 4),
            "Native load rejection branches could not be observed.");
        var ctor = CreateInstructions(video.Methods.Single(m => m.IsConstructor && !m.IsStatic));
        Require(ctor.Cast<object>().Any(i => (Emit.OpCode)opcode.GetValue(i)! == Emit.OpCodes.Brfalse) &&
            HasCall(RunTranspiler(lazy, "DeferConstructor", ctor), "Defer", 1), "Normalized Harmony constructor guard failed.");
        var redraw = row.Methods.Single(m => m.Name == "OnRefresh");
        var firstLayout = RunTranspiler(layout, "Transpile", CreateInstructions(redraw));
        var both = RunTranspiler(lazy, "ReadCatalogThumbnail", firstLayout);
        Require(HasCall(both, "Schedule", 1) && HasCall(both, "CatalogThumbnail", 2), "Catalog transpilers failed in layout-then-lazy order.");
        var reverse = RunTranspiler(layout, "Transpile", RunTranspiler(lazy, "ReadCatalogThumbnail", CreateInstructions(redraw)));
        Require(HasCall(reverse, "Schedule", 1) && HasCall(reverse, "CatalogThumbnail", 2), "Catalog transpilers failed in lazy-then-layout order.");
        var visualizer = gameModule.GetType("DynamicDungeons.FileHandling.UI.LoadedFilesVisualizer");
        Require(HasCall(RunTranspiler(lazy, "ReadCatalogThumbnail",
            CreateInstructions(visualizer.Methods.Single(m => m.Name == "CreateDragable"))), "CatalogThumbnail", 2),
            "Catalog creation transpiler failed.");
        var preparation = CreateInstructions(video.Methods.Single(m => m.Name == "CreateVideoThumbnail"));
        Require(RunTranspiler(lazy, "FixFailedCreate", preparation).Cast<object>().Count(i =>
            (Emit.OpCode)opcode.GetValue(i)! == Emit.OpCodes.Nop) == 2, "Decoder cleanup transpiler failed.");
        Console.WriteLine("Verified all lazy reflection bindings and the normalized Harmony instruction guards without a Unity player.");
    }

    private static System.Collections.Generic.IEnumerable<MethodReference> Calls(MethodDefinition method) =>
        method.Body.Instructions.Select(i => i.Operand).OfType<MethodReference>();

    private static string? CallName(Instruction instruction) => (instruction.Operand as MethodReference)?.Name;

    private static bool Signature(MethodReference method, string type, string name, string result, params string[] parameters)
    {
        return method.Name == name && method.DeclaringType.FullName == type && method.ReturnType.FullName == result &&
            method.Parameters.Select(p => p.ParameterType.FullName).SequenceEqual(parameters);
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidDataException(message);
    }
}
