# CodeLLDB 的 Zig 显示格式（launch 的 preRunCommands 里 `command script import` 进来）。
# 来自 my-agent-tools 的 src/debug/mat_zig.py（同一个作者的工具），改了那边记得同步过来；Zig 插件 @embedFile 它、启动调试时写到 .zig-cache/ide-debug/。
#
# Zig 用 LLVM 后端编出的调试信息（Windows 上是 PDB）里，切片、可空、错误联合、ArrayList 都是普通结构体：
#   []T        {ptr, len}         ?T  {payload, some}      E!T  {payload, error}      ArrayList  {items, capacity}
# LLDB 不认识 Zig，只会原样列出这些字段。这里按类型名注册摘要和合成子项：
#   []const u8 显示成字符串；其它切片、ArrayList 显示 len 并把元素列成子项；可空显示 null 或里面的值；错误联合显示错误名或值。
import lldb

MAX_CHILDREN = 1000
MAX_TEXT = 300


def _raw(valobj):
    return valobj.GetNonSyntheticValue() if valobj.IsSynthetic() else valobj


def _show(v):
    """一个值给人看的样子：有摘要用摘要，否则用值"""
    s = v.GetSummary()
    if s:
        return s
    s = v.GetValue()
    if s is not None:
        return s
    return "{…}"


def _read_text(valobj, ptr, length):
    if length == 0:
        return '""'
    n = min(length, MAX_TEXT)
    err = lldb.SBError()
    data = valobj.GetProcess().ReadMemory(ptr, n, err)
    if not err.Success() or data is None:
        return "<读不到 0x%x>" % ptr
    text = data.decode("utf-8", errors="replace").replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "\\r")
    more = "…（共 %d 字节）" % length if length > n else ""
    return '"%s"%s' % (text, more)


# ───────────── 切片 ─────────────

def text_slice_summary(valobj, internal_dict):
    raw = _raw(valobj)
    ptr = raw.GetChildMemberWithName("ptr").GetValueAsUnsigned()
    length = raw.GetChildMemberWithName("len").GetValueAsUnsigned()
    return _read_text(valobj, ptr, length)


def slice_summary(valobj, internal_dict):
    raw = _raw(valobj)
    return "len=%d" % raw.GetChildMemberWithName("len").GetValueAsUnsigned()


class SliceProvider:
    """切片 / ArrayList 的元素作为子项：[0]、[1]……"""

    def __init__(self, valobj, internal_dict):
        self.valobj = valobj
        self.update()

    def slice(self):
        raw = _raw(self.valobj)
        items = raw.GetChildMemberWithName("items")
        return items if items.IsValid() else raw

    def update(self):
        s = self.slice()
        ptr = s.GetChildMemberWithName("ptr")
        self.addr = ptr.GetValueAsUnsigned()
        self.length = min(s.GetChildMemberWithName("len").GetValueAsUnsigned(), MAX_CHILDREN)
        self.elem = ptr.GetType().GetPointeeType()
        self.size = self.elem.GetByteSize()
        # 文字切片已经显示成字符串，不再把字节一个个列出来
        if self.elem.GetName() in ("u8", "unsigned char", "const u8"):
            self.length = 0
        return False

    def has_children(self):
        return True

    def num_children(self):
        return self.length

    def get_child_index(self, name):
        try:
            return int(name.lstrip("[").rstrip("]"))
        except ValueError:
            return -1

    def get_child_at_index(self, index):
        if index < 0 or index >= self.length or self.size == 0:
            return None
        return self.valobj.CreateValueFromAddress("[%d]" % index, self.addr + index * self.size, self.elem)


def array_list_summary(valobj, internal_dict):
    raw = _raw(valobj)
    items = raw.GetChildMemberWithName("items")
    length = items.GetChildMemberWithName("len").GetValueAsUnsigned()
    cap = raw.GetChildMemberWithName("capacity").GetValueAsUnsigned()
    return "len=%d capacity=%d" % (length, cap)


# ───────────── 可空、错误联合 ─────────────

def optional_summary(valobj, internal_dict):
    raw = _raw(valobj)
    some = raw.GetChildMemberWithName("some")
    if not some.IsValid():
        return None
    if some.GetValueAsUnsigned() == 0:
        return "null"
    return _show(raw.GetChildMemberWithName("payload"))


def error_union_summary(valobj, internal_dict):
    raw = _raw(valobj)
    err = raw.GetChildMemberWithName("error")
    payload = raw.GetChildMemberWithName("payload")
    if not err.IsValid():
        return None
    if err.GetValueAsUnsigned() != 0:
        return _show(err)
    return _show(payload) if payload.IsValid() else "（成功）"


class UnwrapProvider:
    """可空 / 错误联合的子项：有值时就是里面那个值的子项（结构体的字段、切片的元素），没值时没有子项；
    不再列 payload / some / error 这些原始字段"""

    def __init__(self, valobj, internal_dict):
        self.valobj = valobj
        self.update()

    def update(self):
        raw = _raw(self.valobj)
        self.inner = None
        some = raw.GetChildMemberWithName("some")
        err = raw.GetChildMemberWithName("error")
        payload = raw.GetChildMemberWithName("payload")
        if some.IsValid() and some.GetValueAsUnsigned() != 0:
            self.inner = payload
        elif err.IsValid() and err.GetValueAsUnsigned() == 0:
            self.inner = payload
        return False

    def has_children(self):
        return self.inner is not None and self.inner.MightHaveChildren()

    def num_children(self):
        return self.inner.GetNumChildren() if self.inner is not None else 0

    def get_child_index(self, name):
        return self.inner.GetIndexOfChildWithName(name) if self.inner is not None else -1

    def get_child_at_index(self, index):
        return self.inner.GetChildAtIndex(index) if self.inner is not None else None


def __lldb_init_module(debugger, internal_dict):
    cat = debugger.CreateCategory("zig")

    # LLDB 的正则是 POSIX 的（没有前后查找）；同一个类型既有精确名字又有正则匹配时，精确的优先
    def summary(name, fn, regex=True):
        cat.AddTypeSummary(lldb.SBTypeNameSpecifier(name, regex), lldb.SBTypeSummary.CreateWithFunctionName("mat_zig." + fn))

    def synthetic(name, cls, regex=True):
        cat.AddTypeSynthetic(lldb.SBTypeNameSpecifier(name, regex), lldb.SBTypeSynthetic.CreateWithClassName("mat_zig." + cls))

    # 文字切片：[]u8、[]const u8、[:0]u8、[:0]const u8
    for name in ("[]u8", "[]const u8", "[:0]u8", "[:0]const u8"):
        summary(name, "text_slice_summary", regex=False)
    # 其它切片（文字切片也匹配这条，但上面的精确名字优先；它的子项由 SliceProvider 跳过）
    summary(r"^\[(:0)?\]", "slice_summary")
    synthetic(r"^\[(:0)?\]", "SliceProvider")
    # std.ArrayList（不带分配器的 Aligned 和带分配器的 AlignedManaged）
    summary(r"^array_list\.Aligned(Managed)?\(", "array_list_summary")
    synthetic(r"^array_list\.Aligned(Managed)?\(", "SliceProvider")
    # 可空、错误联合
    summary(r"^\?", "optional_summary")
    synthetic(r"^\?", "UnwrapProvider")
    summary(r"!", "error_union_summary")
    synthetic(r"!", "UnwrapProvider")
    cat.SetEnabled(True)
