using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.App.Modules.Duplicates;

/// <summary>Identical files and photo series for the demo machine.</summary>
public sealed class DuplicatesDemoSeed : IDemoSeed
{
    const long MB = 1_000_000;

    public void Seed(PathEnvironment env)
    {
        void Copies(long bytes, int seed, int age, params string[] paths)
        {
            foreach (var p in paths)
            {
                DiskKit.WriteSparse(p, bytes, age, seed, realBytes: 512 * 1024);
                age += 7;
            }
        }
        Copies(3_200_000, 11, 200, Path.Combine(env.Documents, "Taxes", "2024 return.pdf"), Path.Combine(env.Downloads, "2024 return (1).pdf"), Path.Combine(env.Desktop, "2024 return - Copy.pdf"));
        Copies(300 * MB, 12, 90, Path.Combine(env.Videos, "Birthday party.mp4"), Path.Combine(env.Downloads, "Birthday party.mp4"));
        Copies(148 * MB, 13, 40, Path.Combine(env.Downloads, "Figma-Setup.exe"), Path.Combine(env.Downloads, "Figma-Setup (1).exe"), Path.Combine(env.Downloads, "Figma-Setup (2).exe"));
        Copies(24 * MB, 14, 400, Path.Combine(env.Music, "Albums", "Night Drive", "01 Intro.flac"), Path.Combine(env.Music, "Backup", "old", "01 Intro.flac"));
        Copies(1_800_000, 15, 60, Path.Combine(env.Documents, "Contracts", "NDA signed.pdf"), Path.Combine(env.Desktop, "NDA signed.pdf"));
        // A project copy: never selected for you.
        var repo = Path.Combine(env.UserProfile, "source", "repos", "website");
        Directory.CreateDirectory(Path.Combine(repo, ".git"));
        Copies(2_400_000, 16, 30, Path.Combine(repo, "assets", "hero.png"), Path.Combine(env.Pictures, "hero.png"));
        // Found only inside projects: hidden by default.
        var repo2 = Path.Combine(env.UserProfile, "source", "repos", "api");
        Directory.CreateDirectory(Path.Combine(repo2, ".git"));
        Copies(5_000_000, 17, 20, Path.Combine(repo, "data", "seed.db"), Path.Combine(repo2, "data", "seed.db"));

        SeedPhotos(env);
        File.WriteAllText(Path.Combine(env.SystemDrive, ".seeded-duplicates"), "1");
    }

    /// <summary>Two bursts and an edited export, drawn as simple landscapes.</summary>
    static void SeedPhotos(PathEnvironment env)
    {
        var dir = Path.Combine(env.Pictures, "Camera Roll", "2026-08 Lake trip");
        Directory.CreateDirectory(dir);
        for (int i = 0; i < 4; i++)
            Jpeg(Path.Combine(dir, $"IMG_{4120 + i}.JPG"), 1600, 1200, sunX: 0.30 + i * 0.012, hill: 0.62, blur: i == 2 ? 3 : 0, hue: 0, age: 120 - i);
        Jpeg(Path.Combine(dir, "IMG_4120 small.jpg"), 640, 480, sunX: 0.30, hill: 0.62, blur: 0, hue: 0, age: 100);
        for (int i = 0; i < 3; i++)
            Jpeg(Path.Combine(dir, $"IMG_{4301 + i}.JPG"), 1600, 1200, sunX: 0.72, hill: 0.48 + i * 0.006, blur: 0, hue: 1, age: 110 - i);
        Jpeg(Path.Combine(dir, "IMG_4410.JPG"), 1600, 1200, sunX: 0.5, hill: 0.75, blur: 0, hue: 2, age: 95);
    }

    static void Jpeg(string path, int w, int h, double sunX, double hill, int blur, int hue, int age)
    {
        var px = new byte[w * h * 3];
        double sx = sunX * w, sy = h * 0.28, r = h * 0.09;
        for (int y = 0; y < h; y++)
        {
            for (int x = 0; x < w; x++)
            {
                double fy = (double)y / h, fx = (double)x / w;
                double ridge = hill + 0.06 * Math.Sin(fx * 7 + hue) + 0.03 * Math.Sin(fx * 23);
                double R, G, B;
                if (fy > ridge) { R = 40 + 60 * fy; G = 90 + 50 * Math.Sin(fx * 3 + hue); B = 50 + 30 * hue; }
                else { R = 120 + 90 * fy + 30 * hue; G = 170 + 60 * fy; B = 235 - 40 * fy; }
                double d = Math.Sqrt((x - sx) * (x - sx) + (y - sy) * (y - sy));
                if (d < r && fy <= ridge) { R = 255; G = 220; B = 120; }
                if (blur > 0) { double n = Math.Sin(x * 0.9) * Math.Sin(y * 0.7) * blur * 2; R += n; G += n; B += n; }
                int i = (y * w + x) * 3;
                px[i] = (byte)Math.Clamp(B, 0, 255); px[i + 1] = (byte)Math.Clamp(G, 0, 255); px[i + 2] = (byte)Math.Clamp(R, 0, 255);
            }
        }
        BitmapSource bmp = BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgr24, null, px, w * 3);
        if (blur > 0) bmp = new TransformedBitmap(new TransformedBitmap(bmp, new ScaleTransform(0.25, 0.25)), new ScaleTransform(4, 4));
        var enc = new JpegBitmapEncoder { QualityLevel = 88 };
        enc.Frames.Add(BitmapFrame.Create(bmp));
        using (var fs = File.Create(path)) enc.Save(fs);
        var t = DateTime.Now.AddDays(-age);
        File.SetCreationTime(path, t);
        File.SetLastWriteTime(path, t);
    }
}
