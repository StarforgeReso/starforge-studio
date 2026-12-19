using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;
using System.Text.Json;
using Stellar.PhotoStudio.Vmd;

namespace StellarVmdCli;

/// <summary>
/// Standalone Global BPSR CLI wrapper around StellarPhotoStudioPlugin's pure-managed Vmd/ converter.
/// Commands:
///   peek    &lt;file.vmd|.vpd&gt;                          -> prints JSON metadata (kind, frames, fps hint, T-pose hint, morphs, camera)
///   convert &lt;options...&gt;                              -> converts VMD/VPD (+ optional layers &amp; PMX) to a wrapped 36-byte-header .ecsblob
///   camera  &lt;cam.vmd&gt; --out &lt;cam.json&gt; [--fps 30]    -> exports sampled MMD camera track JSON (cuts + Bezier keyframes) for Global FreeCam playback
/// </summary>
internal static class Program
{
    private static int Main(string[] args)
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        if (args.Length == 0)
        {
            Console.Error.WriteLine("Usage: StellarVmdCli <peek|convert|camera> ...");
            return 2;
        }

        try
        {
            return args[0].ToLowerInvariant() switch
            {
                "peek" => CmdPeek(args),
                "convert" => CmdConvert(args),
                "camera" => CmdCamera(args),
                _ => throw new ArgumentException($"Unknown command '{args[0]}'"),
            };
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("ERROR: " + ex.Message);
            return 1;
        }
    }

    private static int CmdPeek(string[] args)
    {
        if (args.Length < 2) throw new ArgumentException("peek requires a file path");
        string path = args[1];
        string ext = Path.GetExtension(path).ToLowerInvariant();
        if (ext == ".vpd")
        {
            var pose = VpdReader.Parse(File.ReadAllBytes(path));
            var obj = new
            {
                kind = "Pose",
                file = Path.GetFileName(path),
                model_name = pose.ModelName,
                bone_keys = pose.Bones.Count,
                distinct_bones = pose.Bones.Count,
                morph_keys = 0,
                camera_keys = 0,
                last_frame = 0,
                duration_30fps = 0.1,
                arm_angle_deg = (double?)null,
                tpose_hint = false,
                head_only = false,
                error = "",
            };
            Console.WriteLine(JsonSerializer.Serialize(obj));
            return 0;
        }

        var info = VmdPeek.Scan(path);
        double armDeg = TposeRule.MeanArmAngleDeg(info);
        bool tpose = TposeRule.LooksTpose(armDeg);
        var res = new
        {
            kind = info.Kind.ToString(),
            file = Path.GetFileName(path),
            bone_keys = info.BoneKeys,
            distinct_bones = info.DistinctBones,
            morph_keys = info.MorphKeys,
            camera_keys = info.CameraKeys,
            last_frame = info.LastFrame,
            duration_30fps = Math.Round(info.LastFrame / 30.0, 2),
            arm_angle_deg = double.IsNaN(armDeg) ? (double?)null : Math.Round(armDeg, 1),
            tpose_hint = tpose,
            head_only = info.HeadOnly,
            error = info.Error,
        };
        Console.WriteLine(JsonSerializer.Serialize(res));
        return info.Kind == VmdKind.Bad ? 1 : 0;
    }

    private static int CmdConvert(string[] args)
    {
        string? vmdPath = null, rigJsonPath = null, rigBlobPath = null, boneNamesPath = null;
        string? idleBlobPath = null, pmxPath = null, outBlobPath = null, reportJsonPath = null;
        var layerPaths = new List<string>();
        bool isVpd = false, noIk = false, looped = true, skirtDynamic = true, skirtShared = false;
        double fps = 30.0, tposeDeg = 0.0, skirtStrength = 0.8, yawDeg = 180.0;
        int? startFrame = null, endFrame = null;

        for (int i = 1; i < args.Length; i++)
        {
            string a = args[i];
            string Next() => i + 1 < args.Length ? args[++i] : throw new ArgumentException($"Missing value for {a}");
            switch (a)
            {
                case "--vmd": vmdPath = Next(); break;
                case "--vpd": vmdPath = Next(); isVpd = true; break;
                case "--layer": layerPaths.Add(Next()); break;
                case "--pmx": pmxPath = Next(); break;
                case "--rig-json": rigJsonPath = Next(); break;
                case "--rig-blob": rigBlobPath = Next(); break;
                case "--bone-names": boneNamesPath = Next(); break;
                case "--idle-blob": idleBlobPath = Next(); break;
                case "--out": outBlobPath = Next(); break;
                case "--report": reportJsonPath = Next(); break;
                case "--fps": fps = double.Parse(Next(), CultureInfo.InvariantCulture); break;
                case "--tpose-deg": tposeDeg = double.Parse(Next(), CultureInfo.InvariantCulture); break;
                case "--skirt": skirtStrength = double.Parse(Next(), CultureInfo.InvariantCulture); break;
                case "--skirt-fixed": skirtDynamic = false; break;
                case "--skirt-shared": skirtShared = true; break;
                case "--yaw": yawDeg = double.Parse(Next(), CultureInfo.InvariantCulture); break;
                case "--start": startFrame = int.Parse(Next(), CultureInfo.InvariantCulture); break;
                case "--end": endFrame = int.Parse(Next(), CultureInfo.InvariantCulture); break;
                case "--no-ik": noIk = true; break;
                case "--no-loop": looped = false; break;
                default:
                    if (vmdPath == null && !a.StartsWith("-")) vmdPath = a;
                    else throw new ArgumentException($"Unknown option: {a}");
                    break;
            }
        }

        if (string.IsNullOrEmpty(vmdPath)) throw new ArgumentException("--vmd or --vpd is required");
        if (string.IsNullOrEmpty(outBlobPath)) throw new ArgumentException("--out is required");

        byte[] vmdBytes = File.ReadAllBytes(vmdPath);
        if (isVpd || Path.GetExtension(vmdPath).Equals(".vpd", StringComparison.OrdinalIgnoreCase))
        {
            var pose = VpdReader.Parse(vmdBytes);
            vmdBytes = VpdReader.ToVmd(pose);
        }

        // Load GameRig (either raw RigDefinitionBlob stripped of 36-byte header + bone names JSON, or rig.json)
        GameRig rig;
        if (!string.IsNullOrEmpty(rigJsonPath))
        {
            rig = GameRig.FromJson(File.ReadAllBytes(rigJsonPath));
        }
        else if (!string.IsNullOrEmpty(rigBlobPath))
        {
            byte[] rawRig = StripEcsHeaderIfPresent(File.ReadAllBytes(rigBlobPath));
            var names = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (!string.IsNullOrEmpty(boneNamesPath) && File.Exists(boneNamesPath))
            {
                var parsed = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(boneNamesPath));
                if (parsed != null)
                {
                    foreach (var kv in parsed) names[kv.Key.ToLowerInvariant()] = kv.Value;
                }
            }
            rig = GameRig.FromBlob(rawRig, names);
        }
        else
        {
            throw new ArgumentException("Either --rig-blob or --rig-json is required");
        }

        // Load MMD reference skeleton (or optional custom PMX)
        MmdSkeleton skel;
        if (!string.IsNullOrEmpty(pmxPath) && File.Exists(pmxPath))
        {
            skel = PmxReader.Load(File.ReadAllBytes(pmxPath));
        }
        else
        {
            skel = MmdSkeleton.FromJson(ReadEmbedded("mmd_ref_skeleton.json"));
        }

        var mapping = BoneMapping.FromJson(ReadEmbedded("mapping_default.json"));

        byte[]? idleClip = null;
        if (!string.IsNullOrEmpty(idleBlobPath) && File.Exists(idleBlobPath))
        {
            idleClip = StripEcsHeaderIfPresent(File.ReadAllBytes(idleBlobPath));
        }

        List<byte[]>? layers = null;
        if (layerPaths.Count > 0)
        {
            layers = new List<byte[]>();
            foreach (var lp in layerPaths)
            {
                if (File.Exists(lp)) layers.Add(File.ReadAllBytes(lp));
            }
        }

        // Flags: 0x08 = hasRootMotionCurves, 0x02 = looped
        uint flags = 0x08u | (looped ? 0x02u : 0u);

        var inp = new VmdConvertInput
        {
            Vmd = vmdBytes,
            Layers = layers,
            Skeleton = skel,
            Rig = rig,
            Mapping = mapping,
            IdleClip = idleClip,
            Start = startFrame,
            End = endFrame,
            YawDeg = yawDeg,
            NoIk = noIk,
            ArmRestTiltDeg = tposeDeg,
            Fps = fps,
            Flags = flags,
            SkirtStrength = Math.Max(0.0, skirtStrength),
            SkirtDynamic = skirtDynamic,
            SkirtSharedPivot = skirtShared,
            Progress = msg => Console.Error.WriteLine(msg),
        };

        var res = VmdConverter.Convert(inp);

        // Wrap raw AnimationClipBlob in Global BPSR's 36-byte BlobAssetHeader wrapper so bpsr_dance_core.py can inject it directly!
        byte[] wrapped = WrapEcsBlobHeader(res.Blob);
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outBlobPath))!);
        File.WriteAllBytes(outBlobPath, wrapped);

        var summary = new
        {
            ok = true,
            out_path = outBlobPath,
            blob_bytes = wrapped.Length,
            payload_bytes = res.Blob.Length,
            start_frame = res.Start,
            end_frame = res.End,
            frames = res.Frames,
            duration = Math.Round((res.Frames - 1) / (fps > 0 ? fps : 30.0), 4),
            fps = fps,
            bones_written = res.Bones,
            bones_keyed = res.Keyed,
            skirt_chains = res.Skirt.Count,
            hip_scale = Math.Round(res.HipScale, 5),
            phash_bad = res.PhashBad,
            has_face = res.Face != null,
            face_summary = res.Face?.Summary() ?? "none",
            convert_seconds = Math.Round(res.Seconds, 3),
            report = res.Report,
        };

        string json = JsonSerializer.Serialize(summary, new JsonSerializerOptions { WriteIndented = true });
        if (!string.IsNullOrEmpty(reportJsonPath))
        {
            File.WriteAllText(reportJsonPath, json, Encoding.UTF8);
        }
        Console.WriteLine(json);
        return res.PhashBad == 0 ? 0 : 1;
    }

    private static int CmdCamera(string[] args)
    {
        string? vmdPath = null, outJsonPath = null;
        double fps = 30.0, scale = 0.08;
        for (int i = 1; i < args.Length; i++)
        {
            string a = args[i];
            string Next() => i + 1 < args.Length ? args[++i] : throw new ArgumentException($"Missing value for {a}");
            switch (a)
            {
                case "--vmd": vmdPath = Next(); break;
                case "--out": outJsonPath = Next(); break;
                case "--fps": fps = double.Parse(Next(), CultureInfo.InvariantCulture); break;
                case "--scale": scale = double.Parse(Next(), CultureInfo.InvariantCulture); break;
                default:
                    if (vmdPath == null && !a.StartsWith("-")) vmdPath = a;
                    else throw new ArgumentException($"Unknown option: {a}");
                    break;
            }
        }
        if (string.IsNullOrEmpty(vmdPath)) throw new ArgumentException("camera requires a VMD file path");

        var motion = VmdReader.Read(File.ReadAllBytes(vmdPath));
        var track = VmdCameraTrack.From(motion.Camera);
        if (track == null || track.Count == 0)
            throw new InvalidDataException("This VMD file contains no camera keyframes.");

        int lastFrame = track.LastFrame;
        int nSamples = Math.Max(1, lastFrame + 1);
        var frames = new List<object>(nSamples);
        for (int f = 0; f <= lastFrame; f++)
        {
            track.Sample(f, out var p);
            var q = VmdCameraTrack.Orientation(p.Rotation, 1, 1, 1);
            var eye = p.Target + q.Rotate(new V3(0, 0, p.Distance));
            frames.Add(new[]
            {
                Math.Round(eye.X * scale, 4),
                Math.Round(eye.Y * scale, 4),
                Math.Round(eye.Z * scale, 4),
                Math.Round(p.Target.X * scale, 4),
                Math.Round(p.Target.Y * scale, 4),
                Math.Round(p.Target.Z * scale, 4),
                Math.Round(p.Rotation.Z * (180.0 / Math.PI), 3),
                Math.Round(p.Fov, 2),
            });
        }

        var payload = new
        {
            source = Path.GetFileName(vmdPath),
            fps = fps,
            scale = scale,
            key_count = track.Count,
            cuts = track.Cuts,
            blended_1frame = track.Blended,
            first_frame = track.FirstFrame,
            last_frame = lastFrame,
            duration = Math.Round(lastFrame / fps, 3),
            // Each entry: [eyeX, eyeY, eyeZ, targetX, targetY, targetZ, rollDeg, fovDeg] in game meters (player-local)
            frames = frames,
        };

        string json = JsonSerializer.Serialize(payload);
        if (!string.IsNullOrEmpty(outJsonPath))
        {
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outJsonPath))!);
            File.WriteAllText(outJsonPath, json, Encoding.UTF8);
            Console.WriteLine(JsonSerializer.Serialize(new
            {
                ok = true,
                out_path = outJsonPath,
                key_count = track.Count,
                cuts = track.Cuts,
                last_frame = lastFrame,
                duration = Math.Round(lastFrame / fps, 3),
            }));
        }
        else
        {
            Console.WriteLine(json);
        }
        return 0;
    }

    private static byte[] StripEcsHeaderIfPresent(byte[] data)
    {
        if (data.Length > 36)
        {
            uint lenField = BitConverter.ToUInt32(data, 12);
            uint allocField = BitConverter.ToUInt32(data, 16);
            if (lenField == (uint)(data.Length - 36) && allocField == 1)
            {
                var stripped = new byte[data.Length - 36];
                Buffer.BlockCopy(data, 36, stripped, 0, stripped.Length);
                return stripped;
            }
        }
        return data;
    }

    private static byte[] WrapEcsBlobHeader(byte[] rawPayload)
    {
        // Pad payload to 16-byte multiple
        int pad = (16 - (rawPayload.Length % 16)) % 16;
        int payloadLen = rawPayload.Length + pad;
        var outBuf = new byte[36 + payloadLen];
        Buffer.BlockCopy(rawPayload, 0, outBuf, 36, rawPayload.Length);

        // 36-byte BlobAssetHeader matching Global BPSR (Unity BlobAssetReference serialized TextAsset):
        // [0..11]  zeros
        // [12..15] uint32 payloadLen
        // [16..19] uint32 allocator = 1
        // [20..23] uint32 deterministic FNV-1a hash
        // [24..35] zeros
        BitConverter.TryWriteBytes(new Span<byte>(outBuf, 12, 4), (uint)payloadLen);
        BitConverter.TryWriteBytes(new Span<byte>(outBuf, 16, 4), 1u);
        uint h = 2166136261u;
        for (int off = 36; off < outBuf.Length; off += 64)
        {
            int end = Math.Min(outBuf.Length, off + 4);
            for (int j = off; j < end; j++)
            {
                h = unchecked((h ^ outBuf[j]) * 16777619u);
            }
        }
        BitConverter.TryWriteBytes(new Span<byte>(outBuf, 20, 4), h);
        return outBuf;
    }

    private static byte[] ReadEmbedded(string logicalName)
    {
        var asm = Assembly.GetExecutingAssembly();
        using var s = asm.GetManifestResourceStream(logicalName)
            ?? throw new FileNotFoundException($"Embedded resource '{logicalName}' not found.");
        using var ms = new MemoryStream();
        s.CopyTo(ms);
        return ms.ToArray();
    }
}
