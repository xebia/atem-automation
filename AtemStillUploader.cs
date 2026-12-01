using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;

namespace AtemAutomation
{
    [ComImport, Guid("28449053-AC7A-49EB-ACD2-D1E0C57DC627"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDiscovery
    {
        [PreserveSig]
        int ConnectTo([MarshalAs(UnmanagedType.BStr)] string address, out ISwitcher switcher, out int failure);
    }

    [ComImport, Guid("01F7477F-8F75-4812-9288-697DC41143A3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISwitcher
    {
        void GetProductName([MarshalAs(UnmanagedType.BStr)] out string name);
        void GetVideoMode(out int mode);
    }

    [ComImport, Guid("33D14916-8E2C-46CC-A63B-2C9213A572C1"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMediaPool
    {
        void GetStills(out IStills stills);
        void GetClip();
        void GetClipCount();
        void CreateFrame(int pixelFormat, uint width, uint height, out IFrame frame);
    }

    [ComImport, Guid("35A1F6A6-D317-4F89-A565-0F0BD414CF77"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFrame
    {
        [PreserveSig] int GetWidth();
        [PreserveSig] int GetHeight();
        [PreserveSig] int GetRowBytes();
        [PreserveSig] int GetPixelFormat();
        void GetBytes(out IntPtr bytes);
    }

    [ComVisible(true), Guid("56663D7A-85A8-4DA0-9B13-2A52D3C7740C"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface ILockCallback
    {
        void Obtained();
    }

    [ComVisible(true), Guid("7AF82DC6-9A43-4CD2-9712-585E6BA159BA"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IStillsCallback
    {
        void Notify(int eventType, IntPtr frame, int index);
    }

    [ComImport, Guid("235C654C-7389-4D3E-AB46-D0078D065940"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IStills
    {
        void GetCount(out uint count);
        void IsValid(uint index, [MarshalAs(UnmanagedType.Bool)] out bool valid);
        void GetName(uint index, [MarshalAs(UnmanagedType.BStr)] out string name);
        void SetName();
        void GetHash();
        void SetInvalid();
        void Lock(ILockCallback callback);
        void Unlock(ILockCallback callback);
        void Upload(uint index, [MarshalAs(UnmanagedType.BStr)] string name, IFrame frame);
        void Download();
        void CancelTransfer();
        void GetProgress();
        void AddCallback(IStillsCallback callback);
        void RemoveCallback(IStillsCallback callback);
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    public sealed class LockCallback : ILockCallback
    {
        public readonly ManualResetEvent Ready = new ManualResetEvent(false);
        public void Obtained() { Ready.Set(); }
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    public sealed class StillsCallback : IStillsCallback
    {
        public readonly ManualResetEvent Finished = new ManualResetEvent(false);
        public int Result;
        public void Notify(int eventType, IntPtr frame, int index)
        {
            if (eventType == 0x636D7074 || eventType == 0x636E636C || eventType == 0x6661696C)
            {
                Result = eventType;
                Finished.Set();
            }
        }
    }

    public static class Uploader
    {
        private const int Argb = 0x61726762;
        private const int Completed = 0x636D7074;

        private static void Log(string logPath, string format, params object[] args)
        {
            string message = String.Format(format, args);
            Console.WriteLine(message);
            File.AppendAllText(logPath, DateTimeOffset.Now.ToString("o") + " " + message + Environment.NewLine);
        }

        public static SortedDictionary<uint, string> FindImages(string folder, uint slotCount, string logPath)
        {
            SortedDictionary<uint, string> images = new SortedDictionary<uint, string>();
            Regex pattern = new Regex(@"^setup_1\.([0-9]+)\.png$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            foreach (string path in Directory.EnumerateFiles(folder))
            {
                Match match = pattern.Match(Path.GetFileName(path));
                if (!match.Success) continue;

                ulong number;
                if (!UInt64.TryParse(match.Groups[1].Value, out number) || number > slotCount)
                {
                    Log(logPath, "Skipping {0}: its slot number exceeds the {1} available slots.", Path.GetFileName(path), slotCount);
                    continue;
                }
                if (number == 0)
                    throw new InvalidOperationException(path + " has an invalid slot number: slots start at 1.");
                uint index = (uint)number - 1;
                if (images.ContainsKey(index))
                    throw new InvalidOperationException(String.Format("Multiple images specify slot {0}: {1} and {2}.", number, images[index], path));
                images.Add(index, path);
            }
            if (images.Count == 0)
                throw new InvalidOperationException("No images match setup_1.<slot>.png within the available slots.");
            return images;
        }

        public static void Run(string address, string folder, string logPath, bool checkOnly)
        {
            if (Thread.CurrentThread.GetApartmentState() != ApartmentState.MTA)
                throw new InvalidOperationException("Run with 64-bit Windows PowerShell using -MTA.");

            Type discoveryType = Type.GetTypeFromCLSID(new Guid("A9CDC765-3787-409D-A1E5-29F4F034A599"), true);
            IDiscovery discovery = (IDiscovery)Activator.CreateInstance(discoveryType);
            ISwitcher switcher = null;
            int failure = 0;
            int hr = 0;
            try
            {
                for (int attempt = 1; attempt <= 12; attempt++)
                {
                    hr = discovery.ConnectTo(address, out switcher, out failure);
                    if (hr >= 0 && switcher != null) break;
                    Log(logPath, "Connection attempt {0}/12 failed (HRESULT 0x{1:X8}, reason 0x{2:X8}).", attempt, hr, failure);
                    if (attempt < 12) Thread.Sleep(TimeSpan.FromSeconds(10));
                }
                if (switcher == null)
                    throw new InvalidOperationException(String.Format("Could not connect to {0}: HRESULT 0x{1:X8}, reason 0x{2:X8}.", address, hr, failure));

                string product;
                int mode;
                switcher.GetProductName(out product);
                switcher.GetVideoMode(out mode);
                Log(logPath, "Connected to {0}; video mode 0x{1:X8}.", product, mode);
                if ((mode & unchecked((int)0xFFFF0000)) != 0x34480000)
                    throw new InvalidOperationException("The switcher is not in an Ultra HD 3840x2160 video mode; images were not uploaded.");

                IMediaPool pool = (IMediaPool)switcher;
                IStills stills;
                pool.GetStills(out stills);
                uint count;
                stills.GetCount(out count);
                SortedDictionary<uint, string> images = FindImages(folder, count, logPath);
                foreach (string path in images.Values)
                {
                    using (Image image = Image.FromFile(path))
                    {
                        if (image.Width != 3840 || image.Height != 2160)
                            throw new InvalidOperationException(path + " must be 3840x2160.");
                    }
                }
                Log(logPath, "Preflight passed: {0} still slots, {1} matching images.", count, images.Count);
                if (checkOnly)
                {
                    foreach (KeyValuePair<uint, string> image in images)
                    {
                        bool valid;
                        string name;
                        stills.IsValid(image.Key, out valid);
                        if (valid)
                        {
                            stills.GetName(image.Key, out name);
                            Log(logPath, "Slot {0}: {1} (configured image: {2})", image.Key + 1, name, Path.GetFileName(image.Value));
                        }
                        else Log(logPath, "Slot {0}: empty (configured image: {1})", image.Key + 1, Path.GetFileName(image.Value));
                    }
                    return;
                }

                StillsCallback transfer = new StillsCallback();
                stills.AddCallback(transfer);
                try
                {
                    foreach (KeyValuePair<uint, string> image in images)
                        UploadOne(pool, stills, transfer, image.Value, image.Key, logPath);
                }
                finally
                {
                    stills.RemoveCallback(transfer);
                    transfer.Finished.Dispose();
                }
            }
            finally
            {
                if (switcher != null) Marshal.ReleaseComObject(switcher);
                Marshal.ReleaseComObject(discovery);
            }
        }

        private static void UploadOne(IMediaPool pool, IStills stills, StillsCallback transfer, string path, uint index, string logPath)
        {
            IFrame frame = null;
            LockCallback lockCallback = new LockCallback();
            bool locked = false;
            bool lockRequested = false;
            bool uploading = false;
            try
            {
                pool.CreateFrame(Argb, 3840, 2160, out frame);
                IntPtr destination;
                frame.GetBytes(out destination);
                int rowBytes = frame.GetRowBytes();
                if (destination == IntPtr.Zero || rowBytes < 3840 * 4)
                    throw new InvalidOperationException("The SDK returned an invalid frame buffer.");

                using (Bitmap source = new Bitmap(path))
                using (Bitmap bitmap = source.Clone(new Rectangle(0, 0, source.Width, source.Height), PixelFormat.Format32bppArgb))
                {
                    BitmapData data = bitmap.LockBits(new Rectangle(0, 0, bitmap.Width, bitmap.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                    try
                    {
                        byte[] row = new byte[bitmap.Width * 4];
                        for (int y = 0; y < bitmap.Height; y++)
                        {
                            Marshal.Copy(IntPtr.Add(data.Scan0, y * data.Stride), row, 0, row.Length);
                            Marshal.Copy(row, 0, IntPtr.Add(destination, y * rowBytes), row.Length);
                        }
                    }
                    finally { bitmap.UnlockBits(data); }
                }

                transfer.Result = 0;
                transfer.Finished.Reset();
                stills.Lock(lockCallback);
                lockRequested = true;
                if (!lockCallback.Ready.WaitOne(TimeSpan.FromMinutes(2)))
                    throw new TimeoutException("Timed out waiting for the stills lock.");
                locked = true;
                Log(logPath, "Uploading {0} to slot {1}...", Path.GetFileName(path), index + 1);
                stills.Upload(index, Path.GetFileNameWithoutExtension(path), frame);
                uploading = true;
                if (!transfer.Finished.WaitOne(TimeSpan.FromMinutes(5)))
                    throw new TimeoutException("Timed out waiting for the still upload.");
                uploading = false;
                if (transfer.Result != Completed)
                    throw new InvalidOperationException(String.Format("Still upload failed or was cancelled (event 0x{0:X8}).", transfer.Result));
                bool valid;
                string uploadedName;
                stills.IsValid(index, out valid);
                if (!valid)
                    throw new InvalidOperationException("The switcher reports the uploaded still is invalid.");
                stills.GetName(index, out uploadedName);
                if (uploadedName != Path.GetFileNameWithoutExtension(path))
                    throw new InvalidOperationException("The uploaded still has an unexpected name: " + uploadedName);
                Log(logPath, "Uploaded slot {0}.", index + 1);
            }
            finally
            {
                try
                {
                    if (uploading) stills.CancelTransfer();
                }
                finally
                {
                    try
                    {
                        if (lockRequested) stills.Unlock(lockCallback);
                    }
                    finally
                    {
                        if (frame != null) Marshal.ReleaseComObject(frame);
                        if (locked) lockCallback.Ready.Dispose();
                    }
                }
            }
        }
    }
}
