namespace TypeLeast.Core;

/// <summary>Hit testing for the two category wedges and their item ring, in DIPs from the center.</summary>
public sealed class HarnessWheelSelection(int skillCount, int mcpCount)
{
    public const float InnerMin = 36, InnerMax = 83, OuterMin = 85, OuterMax = 150;
    public const float CategoryGap = 4, ItemGap = 3;
    private (double X, double Y)? branchAnchor;

    public bool LockedToMcp { get; private set; }
    public bool ShowsMcp { get; private set; } = skillCount == 0 && mcpCount > 0;
    public int? Item { get; private set; }

    public void Move(double x, double y, bool moved)
    {
        Item = null;
        var radius = Math.Sqrt(x * x + y * y);
        if (radius <= InnerMin || radius > OuterMax) LockedToMcp = false;
        if (!moved || radius <= InnerMin || radius > OuterMax)
        {
            branchAnchor = null;
            return;
        }

        var angle = Math.Atan2(y, x);
        if (LockedToMcp || radius >= OuterMin)
        {
            var count = ShowsMcp ? mcpCount : skillCount;
            if (count == 0) return;
            var span = 360.0 / count;
            var offset = (angle * 180 / Math.PI + span / 2 + 360) % 360;
            var within = offset % span;
            if (LockedToMcp || (within >= ItemGap && within <= span - ItemGap))
            {
                Item = (int)(offset / span);
                LockedToMcp = ShowsMcp;
            }
            return;
        }

        // The space between rings and the angular seams can be crossed or released without invoking.
        if (radius > InnerMax || Math.Abs(y) < radius * Math.Sin(CategoryGap * Math.PI / 180)) return;
        var isMcp = y > 0;
        if ((isMcp ? mcpCount : skillCount) == 0) return;
        if (isMcp != ShowsMcp && branchAnchor is { } anchor && InOutwardCorridor(x, y, radius, anchor)) return;
        ShowsMcp = isMcp;
        branchAnchor = (x, y);
    }

    private static bool InOutwardCorridor(double x, double y, double radius, (double X, double Y) anchor)
    {
        if (radius < Math.Sqrt(anchor.X * anchor.X + anchor.Y * anchor.Y)) return false;
        const double spread = 37 * Math.PI / 180;
        var angle = Math.Atan2(anchor.Y, anchor.X);
        var left = Edge(angle - spread);
        var right = Edge(angle + spread);
        var a = Cross(anchor, left, x, y);
        var b = Cross(left, right, x, y);
        var c = Cross(right, anchor, x, y);
        return (a >= 0 && b >= 0 && c >= 0) || (a <= 0 && b <= 0 && c <= 0);
    }

    private static (double X, double Y) Edge(double angle) =>
        (OuterMax * Math.Cos(angle), OuterMax * Math.Sin(angle));

    private static double Cross((double X, double Y) start, (double X, double Y) end, double x, double y) =>
        (end.X - start.X) * (y - start.Y) - (end.Y - start.Y) * (x - start.X);
}
