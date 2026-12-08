using System;
using System.Collections.Generic;

internal struct ThumbnailInstallAttempt
{
    internal bool CpuCopy;
    internal bool Decoder;
    internal bool Direct;
    internal bool Track;

    internal ThumbnailInstallAttempt(bool cpuCopy, bool decoder, bool direct, bool track)
    {
        CpuCopy = cpuCopy;
        Decoder = decoder;
        Direct = direct;
        Track = track;
    }

    internal string Key
    {
        get { return (CpuCopy ? "1" : "0") + (Decoder ? "1" : "0") + (Direct ? "1" : "0") + (Track ? "1" : "0"); }
    }
}

internal static class ThumbnailInstallPlan
{
    internal static ThumbnailInstallAttempt[] Build(bool cpuCopy, bool decoder, bool direct, bool track)
    {
        var list = new List<ThumbnailInstallAttempt>();
        Add(list, new ThumbnailInstallAttempt(cpuCopy, decoder, direct, track));
        if (decoder) Add(list, new ThumbnailInstallAttempt(cpuCopy, false, direct, track));
        if (track) Add(list, new ThumbnailInstallAttempt(cpuCopy, decoder, direct, false));
        if (decoder && track) Add(list, new ThumbnailInstallAttempt(cpuCopy, false, direct, false));
        return list.ToArray();
    }

    private static void Add(List<ThumbnailInstallAttempt> list, ThumbnailInstallAttempt value)
    {
        foreach (var existing in list)
            if (existing.Key == value.Key) return;
        list.Add(value);
    }
}
