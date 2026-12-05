///|
/// Resource limits apply to public ASTs as well as parsed source.
priv struct Budget {
  mut fuel : Int32
}

///|
fn Budget::step(self : Budget, depth : Int32) -> Unit raise DhallError {
  self.fuel -= 1
  if self.fuel < 0 {
    raise Evaluation("Evaluation step limit exceeded")
  }
  if depth > 512 {
    raise Evaluation("Evaluation depth limit exceeded")
  }
}

///|
/// Map immediate children, reporting binder depth.
fn children(
  e : Expr,
  f : (Expr, Int32) -> Expr raise DhallError,
) -> Expr raise DhallError {
  match e {
    At(a, b, x) => At(a, b, f(x, 0))
    Let(n, t, v, b) => Let(n, t.map(x => f(x, 0)), f(v, 0), f(b, 1))
    Lambda(n, t, b) => Lambda(n, f(t, 0), f(b, 1))
    Pi(n, t, b) => Pi(n, f(t, 0), f(b, 1))
    Apply(a, b) => Apply(f(a, 0), f(b, 0))
    Record(fs) => Record(fs.map(p => (p.0, f(p.1, 0))))
    RecordType(fs) => RecordType(fs.map(p => (p.0, f(p.1, 0))))
    UnionType(fs) => UnionType(fs.map(p => (p.0, p.1.map(x => f(x, 0)))))
    Field(x, n) => Field(f(x, 0), n)
    Project(x, ns) => Project(f(x, 0), ns)
    ProjectType(r, t) => ProjectType(f(r, 0), f(t, 0))
    List(xs) => List(xs.map(x => f(x, 0)))
    Annotate(x, t) => Annotate(f(x, 0), f(t, 0))
    If(c, a, b) => If(f(c, 0), f(a, 0), f(b, 0))
    Binary(op, a, b) => Binary(op, f(a, 0), f(b, 0))
    Interpolate(ps, s) => Interpolate(ps.map(p => (p.0, f(p.1, 0))), s)
    Merge(h, u, t) => Merge(f(h, 0), f(u, 0), t.map(x => f(x, 0)))
    ToMap(r, t) => ToMap(f(r, 0), t.map(x => f(x, 0)))
    With(r, path, v) => With(f(r, 0), path, f(v, 0))
    Import(spec) => Import({ ..spec, headers: spec.headers.map(x => f(x, 0)), })
    Assert(x) => Assert(f(x, 0))
    _ => e
  }
}

///|
fn canonical(
  e : Expr,
  names : Array[String],
  depth : Int32,
) -> Expr raise DhallError {
  if depth > 256 {
    raise Evaluation("Expression depth limit exceeded")
  }
  match e {
    Variable(n, k) => {
      let mut skip = k
      for i = names.length() - 1; i >= 0; i = i - 1 {
        if names[i] == n {
          if skip == 0 {
            return Variable("_", names.length() - 1 - i)
          }
          skip -= 1
        }
      }
      // Keep free variables distinguishable from bound de Bruijn indices.
      if n == "_" {
        Variable(n, skip + names.length())
      } else {
        Variable(n, skip)
      }
    }
    Lambda(n, t, b) | Pi(n, t, b) => {
      let input = canonical(t, names, depth + 1)
      let scope = names.copy()
      scope.push(n)
      let body = canonical(b, scope, depth + 1)
      if e is Lambda(_, _, _) {
        Lambda("_", input, body)
      } else {
        Pi("_", input, body)
      }
    }
    Let(n, t, v, b) => {
      let annotation = t.map(x => canonical(x, names, depth + 1))
      let value = canonical(v, names, depth + 1)
      let scope = names.copy()
      scope.push(n)
      Let("_", annotation, value, canonical(b, scope, depth + 1))
    }
    _ => children(e, (x, _) => canonical(x, names, depth + 1))
  }
}

///|
fn shift(e : Expr, amount : Int32, cutoff : Int32) -> Expr raise DhallError {
  match e {
    Variable("_", k) if k >= cutoff => Variable("_", k + amount)
    _ => children(e, (x, bound) => shift(x, amount, cutoff + bound))
  }
}

///|
/// Capture-avoiding substitution, removing the substituted binder.
fn substitute(e : Expr, value : Expr, depth : Int32) -> Expr raise DhallError {
  match e {
    Variable("_", k) if k == depth => shift(value, depth, 0)
    Variable("_", k) if k > depth => Variable("_", k - 1)
    _ => children(e, (x, bound) => substitute(x, value, depth + bound))
  }
}

///|
fn nat(n : @bigint.BigInt) -> Expr {
  if n.compare_int64(9223372036854775807L) <= 0 {
    Natural(n.to_int64())
  } else {
    BigNatural(n.to_string())
  }
}

///|
fn number(e : Expr) -> @bigint.BigInt? {
  match e {
    Natural(n) => Some(@bigint.BigInt::from_int64(n))
    BigNatural(s) | Integer(s) => Some(try! @string.parse_bigint(s))
    _ => None
  }
}

///|
fn sorted_expr(fs : Array[(String, Expr)]) -> Array[(String, Expr)] {
  let out = fs.copy()
  out.sort_by((a, b) => lexical(a.0, b.0))
  out
}

///|
fn get_field(fs : Array[(String, Expr)], n : String) -> Expr? {
  for (k, v) in fs {
    if k == n {
      return Some(v)
    }
  }
  None
}

///|
fn combine_records(
  a : Array[(String, Expr)],
  b : Array[(String, Expr)],
  infer_childsive : Bool,
  types : Bool,
  budget : Budget,
  depth : Int32,
) -> Array[(String, Expr)] raise DhallError {
  budget.step(depth)
  let out = a.filter(p => !b.any(q => p.0 == q.0))
  for (k, v) in b {
    let v = if infer_childsive && get_field(a, k) is Some(old) {
      match (old, v) {
        (Record(x), Record(y)) if !types =>
          Record(combine_records(x, y, true, false, budget, depth + 1))
        (RecordType(x), RecordType(y)) =>
          RecordType(combine_records(x, y, true, true, budget, depth + 1))
        _ =>
          raise TypeError(
            "Recursive record merge has a non-record collision: " + k,
          )
      }
    } else {
      v
    }
    out.push((k, v))
  }
  sorted_expr(out)
}

///|
fn applications(e : Expr) -> (Expr, Array[Expr]) {
  let args : Array[Expr] = []
  let mut head = e
  while head is Apply(f, x) {
    args.push(x)
    head = f
  }
  args.rev_in_place()
  (head, args)
}

///|
fn apply_many(f : Expr, args : Array[Expr]) -> Expr {
  let mut result = f
  for x in args {
    result = Apply(result, x)
  }
  result
}

///|
fn reduce_builtin(
  name : String,
  a : Array[Expr],
  budget : Budget,
  depth : Int32,
) -> Expr? raise DhallError {
  let norm = e => normal(e, budget, depth + 1)
  match (name, a) {
    ("showConstructor", [Field(UnionType(_), key)])
    | ("showConstructor", [Apply(Field(UnionType(_), key), _)]) =>
      Some(Text(key))
    ("showConstructor", [Apply(Builtin("Some"), _)]) => Some(Text("Some"))
    ("showConstructor", [Apply(Builtin("None"), _)]) => Some(Text("None"))
    ("Natural/isZero", [x]) if number(x) is Some(n) => Some(Boolean(n == 0))
    ("Natural/even", [x]) if number(x) is Some(n) => Some(Boolean(n % 2 == 0))
    ("Natural/odd", [x]) if number(x) is Some(n) => Some(Boolean(n % 2 != 0))
    ("Natural/show", [x]) if number(x) is Some(n) => Some(Text(n.to_string()))
    ("Natural/toInteger", [x]) if number(x) is Some(n) =>
      Some(Integer(n.to_string()))
    ("Natural/subtract", [Natural(0L), value]) => Some(value)
    ("Natural/subtract", [_, Natural(0L)]) => Some(Natural(0L))
    ("Natural/subtract", [x, y]) if x == y => Some(Natural(0L))
    ("Natural/subtract", [x, y]) if number(x) is Some(n) && number(y) is Some(m) =>
      Some(nat(if m >= n { m - n } else { @bigint.BigInt::from_int(0) }))
    ("Integer/show", [Integer(s)]) =>
      Some(Text(if s.has_prefix("-") { s } else { "+" + s }))
    ("Integer/toDouble", [Integer(s)]) =>
      Some(Real(integer_double(try! @string.parse_bigint(s))))
    ("Integer/negate", [Integer(s)]) =>
      Some(Integer((-(try! @string.parse_bigint(s))).to_string()))
    ("Integer/clamp", [Integer(s)]) => {
      let n = try! @string.parse_bigint(s)
      Some(nat(if n < 0 { @bigint.BigInt::from_int(0) } else { n }))
    }
    ("Integer/abs", [Integer(s)]) => {
      let n = try! @string.parse_bigint(s)
      Some(nat(if n < 0 { -n } else { n }))
    }
    ("Date/show", [DateLiteral(_, _, _) as value])
    | ("Time/show", [TimeLiteral(_, _, _, _) as value])
    | ("TimeZone/show", [TimeZoneLiteral(_) as value]) =>
      Some(Text(pretty_type(value)))
    ("Double/show", [Real(d)]) => Some(Text(double_text(d)))
    ("Text/show", [Text(s)]) =>
      Some(Text(quote_json(s).replace_all(old="$", new="\\u0024")))
    ("Text/replace", [Text(""), _, haystack]) => Some(haystack)
    ("Text/replace", [Text(needle), replacement, Text(haystack)]) => {
      let chunks = haystack.split(needle).map(s => s.to_owned()).to_array()
      let parts : Array[(String, Expr)] = []
      for i in 0..<(chunks.length() - 1) {
        parts.push((chunks[i], replacement))
      }
      Some(norm(Interpolate(parts, chunks[chunks.length() - 1])))
    }
    ("List/length", [_, List(xs)])
    | ("List/length", [_, Annotate(List(xs), _)]) =>
      Some(Natural(xs.length().to_int64()))
    ("List/reverse", [_, Annotate(List(xs), _) as empty]) if xs.is_empty() =>
      Some(empty)
    ("List/reverse", [_, List(xs)])
    | ("List/reverse", [_, Annotate(List(xs), _)]) => {
      let ys = xs.copy()
      ys.rev_in_place()
      Some(List(ys))
    }
    ("List/head", [t, List(xs)]) | ("List/head", [t, Annotate(List(xs), _)]) =>
      Some(
        if xs.is_empty() {
          Apply(Builtin("None"), t)
        } else {
          Apply(Builtin("Some"), xs[0])
        },
      )
    ("List/last", [t, List(xs)]) | ("List/last", [t, Annotate(List(xs), _)]) =>
      Some(
        if xs.is_empty() {
          Apply(Builtin("None"), t)
        } else {
          Apply(Builtin("Some"), xs[xs.length() - 1])
        },
      )
    ("List/indexed", [t, Annotate(List(xs), _)]) if xs.is_empty() =>
      Some(
        Annotate(
          List([]),
          Apply(
            Builtin("List"),
            RecordType([("index", Builtin("Natural")), ("value", t)]),
          ),
        ),
      )
    ("List/indexed", [_, List(xs)])
    | ("List/indexed", [_, Annotate(List(xs), _)]) => {
      let out : Array[Expr] = []
      for i in 0..<xs.length() {
        out.push(Record([("index", Natural(i.to_int64())), ("value", xs[i])]))
      }
      Some(List(out))
    }
    ("Natural/fold", [x, _, succ, zero]) if number(x) is Some(n) => {
      if n > 10000 {
        raise Evaluation("Natural/fold iteration limit exceeded")
      }
      let mut out = zero
      for _ in 0..<n.to_int() {
        out = norm(Apply(succ, out))
      }
      Some(out)
    }
    ("Natural/build", [builder]) =>
      Some(
        norm(
          apply_many(builder, [
            Builtin("Natural"),
            Lambda(
              "_",
              Builtin("Natural"),
              Binary("+", Variable("_", 0), Natural(1L)),
            ),
            Natural(0L),
          ]),
        ),
      )
    ("List/fold", [_, List(xs), _, cons, nil])
    | ("List/fold", [_, Annotate(List(xs), _), _, cons, nil]) => {
      let mut out = nil
      for i = xs.length() - 1; i >= 0; i = i - 1 {
        out = norm(apply_many(cons, [xs[i], out]))
      }
      Some(out)
    }
    ("List/build", [t, builder]) =>
      Some(
        norm(
          apply_many(builder, [
            Apply(Builtin("List"), t),
            Lambda(
              "_",
              t,
              Lambda(
                "_",
                Apply(Builtin("List"), shift(t, 1, 0)),
                Binary("#", List([Variable("_", 1)]), Variable("_", 0)),
              ),
            ),
            Annotate(List([]), Apply(Builtin("List"), t)),
          ]),
        ),
      )
    _ => None
  }
}

///|
fn normal(e : Expr, budget : Budget, depth : Int32) -> Expr raise DhallError {
  budget.step(depth)
  let norm = x => normal(x, budget, depth + 1)
  match e {
    At(_, _, x) => norm(x)
    Let(_, _, v, b) => norm(substitute(b, norm(v), 0))
    Annotate(x, t) => {
      let v = norm(x)
      if v is List(xs) && xs.is_empty() {
        Annotate(v, norm(t))
      } else {
        v
      }
    }
    Apply(f, x) => {
      let function = norm(f)
      let arg = norm(x)
      if function is Lambda(_, _, body) {
        return norm(substitute(body, arg, 0))
      }
      let e = Apply(function, arg)
      let (head, args) = applications(e)
      if head is Builtin(name) &&
        reduce_builtin(name, args, budget, depth + 1) is Some(result) {
        return result
      }
      e
    }
    Lambda(n, t, b) => Lambda(n, norm(t), norm(b))
    Pi(n, t, b) => Pi(n, norm(t), norm(b))
    Integer(s) => Integer((try! @string.parse_bigint(s)).to_string())
    ToMap(r, t) => {
      let r = norm(r)
      match r {
        Record(fs) if !fs.is_empty() =>
          List(fs.map(p => Record([("mapKey", Text(p.0)), ("mapValue", p.1)])))
        Record(_) if t is Some(t) => Annotate(List([]), norm(t))
        _ => ToMap(r, t.map(norm))
      }
    }
    With(r, path, value) =>
      normalize_update(norm(r), path[:], norm(value), budget, depth + 1)
    Binary("::", schema, value) => norm(complete_record(schema, value))
    Record(fs) => Record(sorted_expr(fs.map(p => (p.0, norm(p.1)))))
    RecordType(fs) => RecordType(sorted_expr(fs.map(p => (p.0, norm(p.1)))))
    UnionType(fs) => {
      let fs = fs.map(p => (p.0, p.1.map(norm)))
      fs.sort_by((a, b) => lexical(a.0, b.0))
      UnionType(fs)
    }
    Field(x, k) => {
      let x = norm(x)
      match x {
        Record(fs) => get_field(fs, k).unwrap_or(Field(x, k))
        Project(r, _) => norm(Field(r, k))
        Binary("//", left, Record(fs)) =>
          match get_field(fs, k) {
            Some(value) => value
            None => norm(Field(left, k))
          }
        Binary(op, Record(fs), right) if op == "//" || op == "/\\" =>
          match get_field(fs, k) {
            Some(value) => Field(Binary(op, Record([(k, value)]), right), k)
            None => norm(Field(right, k))
          }
        Binary("/\\", left, Record(fs)) =>
          match get_field(fs, k) {
            Some(value) => Field(Binary("/\\", left, Record([(k, value)])), k)
            None => norm(Field(left, k))
          }
        _ => Field(x, k)
      }
    }
    ProjectType(r, t) => {
      let t = norm(t)
      match t {
        RecordType(fields) => norm(Project(r, fields.map(p => p.0)))
        _ => ProjectType(norm(r), t)
      }
    }
    Project(x, ks) => {
      if ks.is_empty() {
        return Record([])
      }
      let x = norm(x)
      match x {
        Record(fs) => Record(fs.filter(p => ks.contains(p.0)))
        Project(r, _) => norm(Project(r, ks))
        Binary("//", left, Record(fs)) => {
          let left_keys = ks.filter(k => get_field(fs, k) is None)
          let right = Record(fs.filter(p => ks.contains(p.0)))
          norm(Binary("//", Project(left, left_keys), right))
        }
        _ => {
          let keys = ks.copy()
          keys.sort_by(lexical)
          Project(x, keys)
        }
      }
    }
    List(xs) => List(xs.map(norm))
    If(c, a, b) => {
      let c = norm(c)
      match c {
        Boolean(true) => norm(a)
        Boolean(false) => norm(b)
        _ => {
          let a = norm(a)
          let b = norm(b)
          if a == b {
            a
          } else if a == Boolean(true) && b == Boolean(false) {
            c
          } else {
            If(c, a, b)
          }
        }
      }
    }
    Interpolate(ps, tail) => {
      let mut text = ""
      let out : Array[(String, Expr)] = []
      for (prefix, x) in ps {
        text += prefix
        match norm(x) {
          Text(s) => text += s
          Interpolate(inner, last) => {
            for (p, v) in inner {
              out.push((text + p, v))
              text = ""
            }
            text += last
          }
          v => {
            out.push((text, v))
            text = ""
          }
        }
      }
      text += tail
      if out.is_empty() {
        Text(text)
      } else if out is [("", value)] && text == "" {
        value
      } else {
        Interpolate(out, text)
      }
    }
    Binary(op, a, b) => {
      let a = norm(a)
      let b = norm(b)
      match (op, a, b) {
        ("+", x, y) if number(x) is Some(n) && number(y) is Some(m) =>
          nat(n + m)
        ("*", x, y) if number(x) is Some(n) && number(y) is Some(m) =>
          nat(n * m)
        ("+", Natural(0L), x) | ("+", x, Natural(0L)) => x
        ("*", Natural(0L), _) | ("*", _, Natural(0L)) => Natural(0L)
        ("*", Natural(1L), x) | ("*", x, Natural(1L)) => x
        ("++", Text(x), Text(y)) => {
          if x.length() + y.length() > 1048576 {
            raise Evaluation("Text size limit exceeded")
          }
          Text(x + y)
        }
        ("++", Text(""), x) | ("++", x, Text("")) => x
        ("++", x, y) => norm(Interpolate([("", x), ("", y)], ""))
        ("#", List(x), List(y)) => {
          let out = x.copy()
          out.append(y)
          List(out)
        }
        ("#", Annotate(List(x), _), y) if x.is_empty() => y
        ("#", x, Annotate(List(y), _)) if y.is_empty() => x
        ("&&", x, y) | ("||", x, y) if x == y => x
        ("&&", Boolean(false), _) | ("&&", _, Boolean(false)) => Boolean(false)
        ("&&", Boolean(true), x) | ("&&", x, Boolean(true)) => x
        ("||", Boolean(true), _) | ("||", _, Boolean(true)) => Boolean(true)
        ("||", Boolean(false), x) | ("||", x, Boolean(false)) => x
        ("==", Boolean(x), Boolean(y)) => Boolean(x == y)
        ("!=", Boolean(x), Boolean(y)) => Boolean(x != y)
        ("==", Boolean(true), x) | ("==", x, Boolean(true)) => x
        ("!=", Boolean(false), x) | ("!=", x, Boolean(false)) => x
        ("==", x, y) if x == y => Boolean(true)
        ("!=", x, y) if x == y => Boolean(false)
        ("//", x, y) if x == y => x
        ("//" | "/\\", Record(fs), x) if fs.is_empty() => x
        ("//" | "/\\", x, Record(fs)) if fs.is_empty() => x
        ("//\\", RecordType(fs), x) if fs.is_empty() => x
        ("//\\", x, RecordType(fs)) if fs.is_empty() => x
        ("//", Record(x), Record(y)) =>
          Record(combine_records(x, y, false, false, budget, depth + 1))
        ("/\\", Record(x), Record(y)) =>
          Record(combine_records(x, y, true, false, budget, depth + 1))
        ("//\\", RecordType(x), RecordType(y)) =>
          RecordType(combine_records(x, y, true, true, budget, depth + 1))
        _ => Binary(op, a, b)
      }
    }
    Merge(h, u, t) => {
      let h = norm(h)
      let u = norm(u)
      match (h, u) {
        (Record(fs), Field(UnionType(_), k)) if get_field(fs, k)
          is Some(handler) => norm(handler)
        (Record(fs), Apply(Field(UnionType(_), k), v)) if get_field(fs, k)
          is Some(handler) => norm(Apply(handler, v))
        (Record(fs), Apply(Builtin("Some"), v)) if get_field(fs, "Some")
          is Some(handler) => norm(Apply(handler, v))
        (Record(fs), Apply(Builtin("None"), _)) if get_field(fs, "None")
          is Some(handler) => norm(handler)
        _ => Merge(h, u, t.map(norm))
      }
    }
    Assert(x) => Assert(norm(x))
    Import(spec) => raise MissingImport(spec.path)
    _ => e
  }
}

///|
/// Alpha- and beta-normalize a well-typed, closed expression.
pub fn normalize(source : String) -> Expr raise DhallError {
  let e = canonical(parse(source), [], 0)
  let _ = infer(e, [], 0)
  normal(e, { fuel: 2000000, }, 0)
}

///|
/// Compare closed expressions by inferred type and normalized form.
pub fn equivalent(left : String, right : String) -> Bool raise DhallError {
  let a = canonical(parse(left), [], 0)
  let b = canonical(parse(right), [], 0)
  let ta = infer(a, [], 0)
  let tb = infer(b, [], 0)
  same(ta, tb) && same(a, b)
}

///|
fn same(a : Expr, b : Expr) -> Bool raise DhallError {
  encode_expr(normal(a, { fuel: 2000000, }, 0)) ==
  encode_expr(normal(b, { fuel: 2000000, }, 0))
}

///|
fn quote_json(s : String) -> String {
  Json::string(s).stringify()
}

///|
fn double_text(d : Double) -> String {
  if d.reinterpret_as_uint64() == 0x8000000000000000UL {
    "-0.0"
  } else if d.is_nan() {
    "NaN"
  } else if d.is_inf() {
    if d < 0.0 {
      "-Infinity"
    } else {
      "Infinity"
    }
  } else {
    let s = d.to_string()
    if s.contains(".") || s.contains("e") || s.contains("E") {
      s
    } else {
      s + ".0"
    }
  }
}

///|
fn render_json(e : Expr, depth : Int32) -> String raise DhallError {
  if depth > 256 {
    raise Evaluation("JSON depth limit exceeded")
  }
  let render = x => render_json(x, depth + 1)
  let output = match e {
    Boolean(b) => if b { "true" } else { "false" }
    Natural(n) => n.to_string()
    BigNatural(s) | Integer(s) => s
    Real(d) =>
      if d.is_nan() || d.is_inf() {
        raise JsonError("Non-finite Double cannot be JSON")
      } else {
        double_text(d)
      }
    ByteLiteral(bs) => quote_json("0x" + bytes_to_hex(bs))
    DateLiteral(_, _, _) | TimeLiteral(_, _, _, _) | TimeZoneLiteral(_) =>
      quote_json(pretty_type(e))
    Text(s) => quote_json(s)
    List(xs) | Annotate(List(xs), _) => "[" + xs.map(render).join(",") + "]"
    Record(fs) =>
      "{" + fs.map(p => quote_json(p.0) + ":" + render(p.1)).join(",") + "}"
    Apply(Builtin("Some"), x) => render(x)
    Annotate(Apply(Builtin("Some"), x), _) => render(x)
    Apply(Builtin("None"), _) => "null"
    Field(UnionType(_), k) => quote_json(k)
    Apply(Field(UnionType(_), _), x) => render(x)
    _ =>
      raise JsonError(
        "This value cannot be represented as JSON; apply functions first",
      )
  }
  if output.length() > 1048576 {
    raise Evaluation("JSON output size limit exceeded")
  }
  output
}

///|
/// Exact decimal serialization for arbitrary-precision integers.
pub fn to_json(source : String) -> String raise DhallError {
  render_json(normalize(source), 0)
}

///|
/// Alpha-normalize syntax without evaluating or checking it.
pub fn alpha_normalize(expr : Expr) -> Expr raise DhallError {
  strip_positions(canonical(expr, [], 0))
}

///|
/// Low-level normalization for conformance tooling and open terms.
/// Applications should use normalize_expr to check closed terms first.
pub fn beta_normalize(expr : Expr) -> Expr raise DhallError {
  normal(canonical(expr, [], 0), { fuel: 2000000, }, 0)
}

///|
/// Correctly rounded integer conversion, including the overflow boundary.
fn integer_double(value : @bigint.BigInt) -> Double {
  let negative = value < 0
  let n = if negative { -value } else { value }
  let bits = n.bit_length()
  if bits > 1024 {
    return if negative { -1.0 / 0.0 } else { 1.0 / 0.0 }
  }
  let mut d = if bits <= 53 {
    n.to_uint64().to_double()
  } else {
    let shift = bits - 53
    let mut top = n.shr(shift)
    let remainder = n - top.shl(shift)
    let half = @bigint.BigInt::from_int(1).shl(shift - 1)
    if remainder > half || (remainder == half && top % 2 != 0) {
      top = top + 1
    }
    let mut out = top.to_uint64().to_double()
    for _ in 0..<shift {
      out = out * 2.0
    }
    out
  }
  if negative {
    d = -d
  }
  d
}
