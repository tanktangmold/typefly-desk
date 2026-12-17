namespace TypeflyGuide;

/// 常用后台的说明书（像 HeyClicky 那样：进到哪个网站就告诉 AI 那个网站的门道）。只按窗口标题认，不记你去过哪里。
/// 写的是大概的样子：网站会改版，AI 以屏幕上看到的为准
internal static class AppNotes
{
    private static readonly (string[] Keys, string Note)[] Notes =
    {
        (new[] { "メルカリ", "Mercari", "mercari" },
         "Mercari Shops product edit pages are one long form: 商品名, 商品の説明 (long text: change only the part asked, with find), 販売価格, and 在庫 / 数量 further down. Changes are kept only after the save button at the bottom (usually 更新する): scroll down to it."),
        (new[] { "Shopify" },
         "Shopify admin: after an edit, a bar at the top shows 保存 / Save and 破棄 / Discard: click Save, never Discard. Inventory quantities are in the product's Inventory section or the Inventory page (quantity boxes in the table)."),
        (new[] { "楽天", "Rakuten" },
         "Rakuten RMS: item and inventory pages are long forms; the save button is usually at the bottom (更新する, 変更する or 登録する); 在庫 is set in the inventory (在庫設定) part of the item."),
        (new[] { "Seller Central", "セラーセントラル", "卖家平台" },
         "Amazon Seller Central: on 在庫管理 / Manage inventory, price and quantity can be edited in the product's row; then that row's 保存 / Save (or すべて保存 / Save all)."),
        (new[] { "Google カレンダー", "Google Calendar", "Google 日历", "Google 日曆" },
         "Google Calendar: to move an event, open it, click the pencil (編集 / Edit event), change the date and time boxes (they accept typing), then 保存 / Save; no dragging needed."),
        (new[] { "Excel", "スプレッドシート", "Google Sheets", "Google 表格" },
         "Spreadsheet: click the cell (find it by the row label on the left and the column header on top), type the value, then press Enter; it saves by itself."),
    };

    public static string? For(string windowTitle)
    {
        if (windowTitle.Length == 0) return null;
        foreach (var (keys, note) in Notes)
            if (keys.Any(k => windowTitle.Contains(k, StringComparison.Ordinal))) return note;
        return null;
    }
}
