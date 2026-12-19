/// Made-up messages of several paragraphs and blocks, the same on the Mac and the iPhone, for the pictures of how a
/// bubble spaces them (issue #363): `ZYX_DESK_SAMPLE=paragraphs` on the Mac, `-remoteSampleParagraphs YES` on the
/// iPhone.
public enum ParagraphSample {
    /// The person's words, in 2 paragraphs, the second of 2 lines.
    public static let person = "幫我看一下泡泡的間距\n\n段落之間太擠了\n分不出來哪裡換段"

    /// Kilo's words, in 5 paragraphs, one of them 2 lines.
    public static let paragraphs = """
    新版已經裝到 iPhone 了，PR 也合併了。

    泡泡裡的段落之間多了一點空白，每段的開頭一眼就看得到。
    同一段裡的換行還是原本的行距。

    Mac 和 iPhone 用同一個數值，改一個地方兩邊都會跟著變。

    對照圖放在 dev.zyx.tw，上面是改之前，下面是改之後。

    你有空再看一眼就好。
    """

    /// Kilo's words with a list, a table, code and a quote.
    public static let blocks = """
    今天做了 3 件事：

    - 段落間距
    - 清單間距
      - 巢狀的一點
    - 表格與程式碼

    | 項目 | 結果 |
    |---|---|
    | iOS | 過 |
    | Mac | 過 |

    ```
    swift test
    ```

    > 引言也是一個區塊。
    """
}
