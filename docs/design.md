# cancho-schema: a schema as data

> **Status: slices 1 and 2 built** (builder, validator, pointers, `problem+json`,
> JSON Schema generation); assembling the OpenAPI document is `cancho-web`'s. §9 records what building it found, and
> corrects the sections it contradicted. Where a claim rests on something
> measured it says what and where; where it does not, it says so.

## 1. What it is for

`cancho` has the pieces of a request path: `std.http` parses, `std.route`
picks a handler, `std.json` reads and writes. What an API needs next, and what
`examples/api` does by hand in `add`, is *checking the body*: is `a` present,
is it an integer, did it fit, what do we say when it is not. Written by hand
that is forty lines per endpoint, the first error wins, and the documentation
is a separate artefact that drifts.

The aim is one declaration of a body's shape, from which three things follow
and cannot disagree: validation, the error response, and the OpenAPI document.
It is the principle `lex-os` states for its grant -- *one declaration, several
enforcement points* -- applied to a request body.

## 2. Why data, not types

Python's answer (pydantic) is a class whose annotations are read by a library.
`cancho` has no reflection, no macros and no traits, so there is nothing to
read an annotation. It has the opposite property: a value built once and walked
many times is the idiom the library already uses (`route.Router`, `std.map`).
So a schema is a **value** -- an arena of nodes in a `Vec[int]` plus a byte pool
for names and messages -- built at start-up:

```
var s = schema.empty(heap);
let (s1, user) = schema.object(heap, s);
let (s2, _) = schema.field(heap, s1, user, "name",  schema.string(1, 64), required);
let (s3, _) = schema.field(heap, s2, user, "age",   schema.int(0, 150),   optional);
```

(Shape indicative; the real signatures follow `std.route`'s conventions and are
settled in the first slice.) A schema is `res`, ended with `drop`, threaded
through the builder like a `Buffer` is. Because it is data it can also be
**hashed**: the canonical JSON Schema it generates (§5) is deterministic, so a
schema has an identity in the sense `docs/canonical-ast.md` gives a function.

## 3. Validation

`validate(schema, root, body, tape, slots, errors)` walks the schema and the
`std.json` tape together and fills two caller-provided slices, the way
`http.parse` fills its table:

* **`slots`**: for each field of the schema, in declaration order, the tape node
  of the value found (or `-1`). After a successful validation the application
  reads values through them without searching again --
  `json.to_int(body, tape, slots[AGE])` -- and cannot meet a missing or
  mistyped one, because validation said so. There is no generated struct; the
  slot table is the typed view.
* **`errors`**: every error found, not the first. Each is a few ints: which
  schema node, which tape node, which code. Beyond a limit (default 32) they are
  counted, not stored, so a hostile body cannot make the error list large.

**v1 vocabulary** (each is cheap with a tape and a pool; none needs a library
that does not exist):

| | |
|---|---|
| types | object, array, string, integer, number, boolean, null (as `nullable`), any |
| object | per-field `required`; unknown fields `reject` or `ignore` (default `reject`) |
| integer | `minimum`, `maximum`; a whole number written as a float (`150.0`, `1.5e2`) is an integer, as in JSON Schema (§11); a value outside `int`'s range is an error, not a wrap (`json.fits_int`) |
| number | `minimum`, `maximum` |
| string | `min_length`, `max_length` in **code points** (`std.utf8`), `enum` of strings |
| array | `min_items`, `max_items`, one item schema |

**Decided, so it is not rediscovered:**

* **No coercion.** `"3"` is not an integer. A framework that silently converts
  is deciding what the client meant. (`150.0` *is* an integer -- see §11, which
  corrects this section: it said it was not.)
* **Duplicate keys: the first wins**, because that is what `json.get` does
  (`std/json.cho`, the comment on `get`). The validator and the reader must agree
  on which `age` an object has; if they did not, a body could pass validation on
  one and be read as the other.
* **Strict JSON underneath** (`std.json` refuses what RFC 8259 refuses), so
  "valid" never means "valid after a lenient parse".

**Not in v1, and why:** `oneOf`/`allOf`; `format` (`email`, `date-time`: each
is a small grammar, added when an endpoint needs one); `uniqueItems`; defaults.
(`pattern` came later, with an engine of its own: §15; `$ref`/`$defs` and
recursion later still, with a cycle check: §16.)

## 4. Errors

RFC 9457 `application/problem+json`:

```json
{"type":"about:blank","title":"Unprocessable Content","status":422,
 "errors":[{"pointer":"/age","code":"maximum","detail":"must be at most 150"},
           {"pointer":"/name","code":"required","detail":"is required"}]}
```

`pointer` is an RFC 6901 JSON pointer, built from the tape path on demand (an
error stores node indices, not strings, so recording one allocates nothing).
Messages are fixed text selected by `code`; the body's own bytes are never
echoed into an error without going through `json.put_string`'s escaping.

## 5. OpenAPI and JSON Schema

`json_schema(heap, &s, root) -> Buffer` writes the JSON Schema (2020-12,
the dialect OpenAPI 3.1 uses) for a node. Field order is declaration order and
nothing is hashed or sorted by address, so the output is deterministic:
the same schema yields the same bytes on every run, which is what lets it be
hashed, diffed and checked in.

A node given a name (`add_def`) is written once, under `$defs`, and referred to
with `$ref` where it is used; `json_schema_under` writes the references for a
document that holds the names itself, as OpenAPI's `components/schemas` does
(§16).

The web layer assembles the whole OpenAPI document from its route table and
these fragments; this crate is responsible only for the schema half.

## 6. How it will be tested

The standard this repository inherits from `cancho`:

* **Differential, against an independent implementation.** A corpus of
  (schema, body) pairs, validated here and by a reference validator in another
  language, compared by *verdict and error set*. `std.json`'s float parsing was
  tested this way and it found real bugs.
* **Mutation checks.** A test that survives a deliberate break of the rule it
  names is not testing it.
* **Hostile input.** Deep nesting, a million-element array, a body of one
  hundred thousand unknown keys, a string of invalid UTF-8: none may reach a
  panic or allocate more than the limits say. `cancho` requires that no input
  reach a trap it did not declare.
* **The generated schema validates what the validator accepts**: bodies the
  validator accepts must be accepted by a stock JSON Schema validator given
  `json_schema`'s output, and the reverse. That is the check that the two
  halves of "one declaration" are really one.

## 7. Packaging

A `cancho` package (`docs/package-system.md` in that repo): the module's files
(`src/*.cho`, joined into one by `scripts/publish.sh`, §15.5) published into a
`.cancho-vcs` store with `vcs publish --std`, consumed by
`vcs lock` + `vcs fetch` + `build --std`. It needs the compiler's bundled `std`
and **nothing pins which `std`**: a store records no hash of the library it was
published against (`package-system.md` §4.8). This repository will record the
`cancho` version it is tested against in CI, because the toolchain will not.

## 8. Open questions

1. **Where the builder's ergonomics land.** Threading a linear `Schema` through
   every call is the idiom, but a schema of thirty fields is thirty
   `let (s, _) = ...`. Whether a table-driven builder (one call taking a
   declarative `[int]` description) is better is a question for the first
   slice, decided by writing both for the `/add` and `/users` examples.
2. **Code points or bytes** for string length. *Answered for v1 in §9: bytes.*
3. **Recursion.** *Answered in §16:* through a name, validated to the depth the body has.

## 9. What building slice 1 found

**Open question 2, string length: first answered "bytes", then corrected (§12).**
Slice 1 counted the bytes of the decoded text, reasoning that counting code points
of an escaped string needs somewhere to decode it and the validator has no heap.
That reasoning was wrong -- the source text can be counted without decoding it --
and the answer was wrong for clients: JSON Schema's `maxLength` counts code points,
so a 16-character tag of Japanese was refused as 48 bytes. §12 has the fix; the
text that stood here said bytes and said the divergence was disclosed. It was
disclosed in a keyword no client reads.

**§3 said number bounds were in v1; they are not.** `bits_of` reads a float's
bits but the language has no inverse, so a `Vec[int]` arena cannot hold a float
bound and read it back. `new_number` takes no bounds. This waits on either the
inverse builtin or a second arena of floats.

**The pointer for a missing required field was not escaped -- and the hand-written
test blessed it.** `required` pointers appended the field's name raw, so a field
named `c~d` produced `/c~d` where RFC 6901 says `/c~0d`. The unit test had the
same wrong expectation, written from the implementation instead of the RFC. The
differential test, whose reference is an independent library, caught it on its
second seed; both are fixed, and the unit test now says `/c~0d`.

**Decided where the reference and the design differed, so it is not rediscovered:**

* **`nullable` wins over `choice`.** A nullable string with a set of allowed
  values accepts `null` (FastAPI's `Optional[Literal[...]]` does). JSON Schema's
  `enum` applies to every type, so the *generator in slice 2 must add `null` to
  the `enum`*; the differential test's reference already does.
* **A value of the wrong type is one error.** JSON Schema reports `type` and
  `enum` both for `true` against an enum of strings; `schema` reports `type` and
  stops. The reference drops the `enum` error at a path that already has a `type`
  one.
* **An integer outside `int` is `range`, not `type`**, and its bounds are not
  consulted. `1.0` is `type`.
* **Fields under an array leave their slots unset** (§3's slot table): an object
  in an array has many values for one field. Tested.

**Measured.** 13 unit tests; the differential test on 18 seeds of 250 cases each
agrees; five deliberate off-by-ones (`max`, `min`, `~` escaping, `max_length`,
`min_items`) each fail it on every one of four seeds, and the unknown-key check
disabled fails 26 of 250. A first version of the generator let `max` and `~`
survive (it rarely produced a value exactly at a bound, or an error under a key
with a `~`); biasing it to the ends of ranges is what made it catch them.

## 10. What building slice 2 found

`json_schema(heap, schema, node)` writes JSON Schema 2020-12, compact and in the
order things were added (properties, `required`, `enum` members), so the same
schema is the same bytes on every run.

**The check §6 promised, and what it turned up.** The differential test now has
the library *generate* each schema, then (a) requires it to equal the schema the
test generator meant, and (b) validates every document with the reference
library against *the generated schema* and requires the same errors the
library's own validator reported. Six deliberate breakages of the generator
(drop `null` from a nullable `enum`, drop `additionalProperties`, invert
`maximum`, invert `required`, off-by-one `minLength`, and the others in the
README's list) each fail it; and 24 seeds of 250 cases agree.

**(Corrected in §12.)** This section first said one difference could not be
removed: string length in bytes, disclosed by an `x-length-unit` keyword. It could
be removed, the keyword is gone, and the generated schema is plain JSON Schema.

**A nullable choice lists `null` in its `enum`** (§9's note to this slice, done):
`{"type":["string","null"],"enum":["red","green",null]}`.

**Not done here.** The OpenAPI document itself -- paths, parameters, responses
-- is assembled by `cancho-web` from its route table and these fragments. (A
node used twice is written once when it is named: §16.)

## 11. What running a real service against it found

`cancho-web` has `examples/users`: a service that validates with `schema`, answers
with `problem+json`, and serves an OpenAPI document that embeds `json_schema` of
the same nodes. Its end-to-end test generates requests *from that document* with
Schemathesis. The first run found one defect in this repository that nothing here
had caught.

**`150.0` is an integer, and the validator said it was not.** §3 and slice 1
decided "`1.0` is not an integer" -- no coercion. But `json_schema` writes
`"type":"integer"`, and in JSON Schema that accepts `150.0`: so the document
promised clients something the server refused, and Schemathesis, whose generator
follows the standard, sent `"age": 150.0` and was refused. Python's `json.dumps(150.0)` is
`150.0`, so a Python client does this by accident every day.

Two things made it possible, and both are worth recording:

* The differential test did not catch it **because it had been bent to agree**:
  the reference's `integer` type was redefined to reject floats, to match the
  decision. A reference that has been adjusted to a decision cannot disagree with
  it. The decision was wrong, and only a tool with its own opinion of what the
  *generated document* means -- Schemathesis, reading the schema as the standard
  does -- could say so.
* The unit test pinned the decision, so it passed.

**The fix.** `integral` accepts a number that is a whole value however it is
spelled (`150`, `150.0`, `1.5e2`); a fraction is `type`; a whole value beyond
`int` is `range`; bounds are checked on the value. Reading it back is a new
public function, `schema.to_int(body, tape, node)`, because the obvious
`json.to_int` answers 0 for a float node -- the example called it and would have
stored `"age": 0` for a request that said `150.0`, silently. The differential
test's reference is no longer bent on this point (it only adds the int64 bound),
and it generates float-spelled integers; disabling float acceptance now fails it
on every seed.

**Also found, in `cancho-web`'s example rather than here** (recorded there): an
unknown query parameter had to be refused for the same reason unknown body fields
are, and the document had to state the integer maximum the server enforces.

## 12. A second defect from the same service: string length

The same Schemathesis run, once `150.0` was fixed, sent `"tags": ["日本語…"]`
(sixteen characters, forty-eight bytes) against a `maxLength: 16` and was refused.

The slice-1 reasoning for counting bytes (§9, now corrected) was that counting
code points of an *escaped* string needs somewhere to decode it. It does not:
`std.json` has already checked the source is well-formed UTF-8 with no lone
surrogate, so a code point can be counted straight off the text between the
quotes -- a byte that is not a continuation byte starts one, a short escape
(`\n`) is one, `\uXXXX` is one, and a surrogate pair (`\ud83d\ude00`, twelve
characters) is one. `code_points` does that, allocates nothing, and the
validator stays heapless.

The differential test had a rule that **kept length-bounded strings ASCII**, so
that bytes and code points agreed. That rule is how the divergence stayed
invisible; it is gone, and the generator's alphabet now has one-, two- and
three-byte characters and astral ones (an escaped pair half the time). Three
deliberate breakages of the counter (a pair counted twice, bytes counted instead
of code points, an escape not counted) each fail the unit and differential tests.

**The pattern, twice now (§11, §12):** a decision recorded as "disclosed" is not
a decision a client can see, and a test restricted to the inputs where two
semantics agree cannot find the day they stop agreeing.

## 13. A constraint the store imposes belongs in the schema (U+0000)

Found by Schemathesis against `cancho-web`'s users service on PostgreSQL (`cancho-pg`): the body
`{"name":"\u0000"}` satisfies the schema -- a JSON string may hold U+0000, and `"type":"string"` accepts it
-- and PostgreSQL `text` cannot store it. The first answer was a 503; correcting it to a 422 is wrong too,
because the OpenAPI document says that body is valid, and a request the contract accepts and the service then
refuses is the same defect as the `150.0` of §11 from the other side. So the refusal is *in* the schema, where
the document is generated from: `forbid_nul(s, node)` makes a string node refuse the escape `\u0000`
(error `nul`, "must not contain U+0000"), and the JSON Schema for that node carries
`"pattern":"^[^\\u0000]*$"`, which is what Schemathesis, `jsonschema` and a client generator all read.

* **Only the escape.** A raw U+0000 byte is not valid inside a JSON string, so `std.json` has refused it before
  the schema looks; the escape is the one spelling. The scan walks escapes the way `code_points` does, so
  `\\u0000` (an escaped backslash, then the characters `u0000`) is not a NUL, and `\u00000` is a NUL and a zero.
* **Per node, not global.** A tag in a `json` column may hold it (PostgreSQL's `json` stores the text; `jsonb`
  would not), so the node that does not need the rule does not carry it.
* **Checked** by the unit tests (the cases above, other escapes, a surrogate pair, a node that did not ask,
  length and `nul` reported together, and the document), and by the differential test, which now gives a
  random fifth of string nodes the flag and puts a U+0000 into a fifth of generated strings; the reference
  is `jsonschema` with a `pattern`. Four mutations (the scan always false, the flag not consulted, the pattern
  not written, an escape skipped one byte too short) each fail a suite; the last only the unit test, because
  the differential alphabet has no backslash.

## 14. Text that is not JSON (`check_text`)

`cancho-web` designs validating a request's path, query and header parameters before the handler
runs (its `docs/design.md` §9). Those arrive as text, with no tape, and the node that documents
a parameter -- the same node, so the contract cannot say one thing and the server another -- has
to judge it. The first slice of that is here: `check_text(s, node, text)`, with `int_of_text` and
`bool_of_text` to read a value after it said 0.

**Decided.**

* **The same codes, the same bounds, the same order of kinds as `check`.** A parameter that
  breaks a rule gets the code a body would: `type`, `range`, `minimum`, `maximum`, `min_length`,
  `max_length`, `choice`, `nul`. A client that switches on codes handles both.
* **One error per text, the first.** A body can have many errors because it has many values; one
  text has one value, and "too short" together with "not a choice" adds a sentence, not
  information. The order is the order `check` tests them in. (`cancho-web` collects an error per
  *parameter*, which is the useful axis.)
* **No coercion.** An integer is an optional `-` and one or more ASCII digits and nothing else:
  `+5`, `5.0`, `1e2`, `0x5`, ` 5` and the empty text are `type`. This is *not* §11's rule for
  bodies, and the difference is deliberate: `150.0` is JSON Schema's integer because JSON has one
  number syntax and a client that serializes a float sends it; a query string has no float to
  serialize. Leading zeros are digits (the hand-written parser in `cancho-web`'s example accepted
  them; changing which requests are valid is a contract change and belongs in its own slice).
* **`range`, not a 17-digit cap.** `cancho-web`'s sketch carried over the 17-digit limit of its
  hand-written `number_of`. A cap the node does not state is the defect §11 and `cancho-web`
  §7 describe -- true of the server, false of the contract -- so the limit here is `int`'s own: a
  magnitude past `int_max()` is `range`, and a node that wants a tighter limit declares one, as the
  users example's `id` already does (`maximum` 99999999999999999). `-9223372036854775808` is
  `range`: the one value a magnitude built as a non-negative number cannot hold, and not worth a
  second code path.
* **UTF-8 is checked.** `std.json` has already refused malformed text before `check` counts code
  points; a header or a decoded path segment has been checked by no one, and `check_text` counts
  code points the same way (§12), so it must not count a malformed sequence. Malformed is `type`:
  shortest forms only, no surrogate (U+D800..U+DFFF), nothing past U+10FFFF.
* **The text is decoded.** Percent-decoding needs a destination buffer and a validator that
  allocates would not be this one, so a caller with an encoded value decodes it first. A header
  needs none.
* **A node that is not a parameter refuses.** `number`, `array` and `object` nodes judge every
  text `type`, so a declaration made by mistake cannot become a validator that accepts anything;
  `any` accepts everything. Nullability is not consulted: text has no `null`.

**Checked** by 8 unit tests: the integer grammar (including each of the non-integers above); the
edges of `int` (`9223372036854775807` is a value, `...808` and thirty nines are `range`, a non-digit
after a value that no longer fits is still `type`, and 36 leading zeros are a 7); bool; code points
(2-byte and 4-byte) and `add_choice`; well-formed UTF-8 against 25 byte sequences (8 well formed, 17 not) (the ends of each
range, a lone continuation, a truncated lead, overlong two-, three- and four-byte forms, a surrogate
both ends, past U+10FFFF, `0xFE` and `0xFF`); `forbid_nul` on a real zero byte; the order of errors;
and the kinds that are not parameters. Five mutations (the overflow guard off by one, the surrogate
range's edge, the four-byte overlong limit, `forbid_nul` ignored, `0xC0` and `0xC1` accepted as
leads) each fail a test. **Not extended:** `tests/differential.py`. It compares the validator with
`jsonschema` on JSON documents; text has no reference implementation there, and the rule that
matters (an integer is digits) would be tested against the same rule written again in Python.
The existing differential run (seeds 1-2, 250 cases each) and both examples' output are unchanged.

## 15. `pattern` on a string node

A string node can carry a `pattern`: JSON Schema 2020-12's keyword (and so OpenAPI 3.1's), an ECMA-262
regular expression that the string must match *somewhere* -- it is not anchored unless it says `^` or `$`.

```
let (s1, code) = schema.new_string(heap, s, 1, 16);
s = schema.add_pattern(heap, s1, code, "^[a-z][a-z0-9-]*$");
```

**No engine to reuse.** *Read:* the compiler's `std` has no regular expressions at the revision CI builds
with (`ls std` at `f4ead824`: no module, and `grep -ril regex std` finds nothing), nor at `cb0d734b`
(`cancho-web`'s) or the compiler's current `main`. So `src/pattern.cho` has the smallest engine the keyword
needs, for a stated subset, and refuses the rest when the node is declared.

### 15.1 The subset

| Taken | |
|---|---|
| literals | any code point but `^ $ \ . * + ? ( ) [ ] { } \|`, and `\` before one of those or `/` |
| `.` | any code point but the line terminators U+000A, U+000D, U+2028, U+2029 |
| classes | `[...]`, `[^...]`, ranges `a-z`, a `-` first or last (or `\-`) is itself |
| escapes | `\d \D \w \W \s \S` (ECMA-262's: `\d` and `\w` ASCII, `\s` its WhiteSpace and LineTerminator), `\n \t \r \f \v \0`, `\xHH`, `\uXXXX` (a surrogate pair of them is one code point); in a class also `\b` (U+0008) |
| anchors | `^` the start of the text, `$` its end (no multiline mode: `$` is not before a final newline), anywhere in the pattern |
| quantifiers | `* + ? {n} {n,} {n,m}`, greedy or lazy (`*?`: whether a text matches does not depend on it), `n` and `m` at most 1,000 |
| groups | `( )`, `(?: )`, alternation `\|`, nested at most 32 deep |

| Refused (`pattern_take` answers the code, `rule` its tag) | |
|---|---|
| `schema.pattern.backreference` | `\1`..`\9`, `\k<name>` |
| `schema.pattern.lookaround` | `(?=`, `(?!`, `(?<=`, `(?<!` |
| `schema.pattern.unsupported` | in ECMA-262 but not here: `\b`, `\B`, `\p{..}`, `\P{..}`, `\cX`, `\u{..}`, named groups and every other `(?`, an octal `\01`, a lone surrogate `\ud800`, `[]` and `[^]` (ECMA-262 reads them as nothing and everything; Python's `re` reads a `]` there as a literal, so a pattern two engines read differently is not taken) |
| `schema.pattern.syntax` | not a regular expression of the subset: an unbalanced `(` or `)`, a `]` or `}` that closes nothing, a quantifier with nothing to repeat (`*a`, `a**`, `^*`), a `{` that is not a whole quantifier (`a{2`, `a{,3}`; ECMA-262's Annex B reads some of these as literals, its `u` mode does not), `{3,2}`, a range `z-a` or one with a class at an end (`[\d-z]`), an unknown escape (`\q`, `\-` outside a class), a short `\x`/`\u`, bytes that are not UTF-8 |
| `schema.pattern.size` | more than 1,024 bytes, a count past 1,000, groups deeper than 32, or an automaton past the limits of §15.2 |
| `schema.pattern.kind`, `schema.pattern.twice`, `schema.node` | the node is not a string, already has a pattern, or is not a node |

*Choice:* the subset is what JSON Schema documents and OpenAPI generators write -- identifiers, codes,
dates, `^[^\u0000]*$` -- and every refusal names its reason, so widening it later is a change with an
asker. *Choice:* **code points, not UTF-16 units.** ECMA-262 without the `u` flag would read `😀` as two
characters; with it, as one, which is how Python's `re` (and so `jsonschema`) and §12's lengths read it.

### 15.2 Matching is bounded

A pattern is compiled when it is declared, in three steps, and only the last is kept:

1. **Parsed** into a tree, in slices sized from the pattern's length (no step of the parser reads a byte
   twice, and it recurses once per group, at most 32 deep).
2. **A Thompson NFA**, built from the end of each sequence; `{n,m}` is `n` copies and `m - n` optional ones.
3. **A DFA by subset construction**, over *intervals* of code points: the code points are cut at both ends
   of every range the pattern names (at most 256 intervals), so one column of the table serves every code
   point of an interval. The search is unanchored by adding the start's closure at every step; a state
   that holds the match accepts at once, one whose closure over `$` holds it accepts at the end, and `^`
   holds only in the first state.

**The bound.** Matching a text of `n` code points is `n` steps, each a binary search of the interval cuts
(at most 8 probes for 256) and one table read: **time O(n log K), memory O(1), no allocation, no
backtracking.** The validator stays heapless (§12). `^(a+)+$` and `(x+x+)+y` against 20,000 `a`s, the
classic exponential cases for a backtracking engine, are a unit test.

**Declaring is bounded too, by refusal.** At most 512 NFA states, 256 intervals, 256 DFA states (so at most
65,536 successors stored) and 100,000 compiler steps (`(?:){1000}` makes no state, so states alone do not
bound the work). Past any of them the pattern is `schema.pattern.size`: `x{600}` (states),
`(a|b)*a(a|b){7}` (DFA states: the subset construction is exponential there, and the limit is where it
stops), `(((?:){1000}){1000}){1000}` (steps). *Measured* with a program outside the repository that declares
the patterns below with `pattern_take` and is timed whole (`time`, three runs): 14 patterns -- 12 realistic
(an e-mail address with the RFC 5322 local part, a UUID, `^\d{4}-\d{2}-\d{2}$`, `^[a-z]{1,250}$`,
`(a|b)*a(a|b){6}`, ...) and two refused by size -- in 6 ms together; four built to approach the limits (a
class of 45 code points repeated 100 times then `(a|b)*a(a|b){5}`, an alternation of 46 branches, 120
pairs of classes, and one refused by size) in 58 to 79 ms together.

### 15.3 Errors, documents, declaring

* **Error `pattern`**, "does not match the pattern" (code 13, `err_pattern()`), at the string's pointer,
  after the others a string can have: length, choice, U+0000, pattern. A body gets all of them; `check_text`
  the first, as §14 has it.
* **The body's escapes are read as what they spell** (`\u00e9` is `é`, a surrogate pair is one code
  point, `\"` `\\` `\/` are themselves), off the source text as §12 counts it.
* **The document says the pattern as it was given.** A schema object has one `pattern`: with `forbid_nul`
  as well, the declared one is `pattern` and the U+0000 rule goes in `"allOf":[{"pattern":"^[^\\u0000]*$"}]`;
  a node with only `forbid_nul` is written as before.
* **Refused when declared.** `add_pattern(heap, s, node, pattern)` traps on a pattern it does not take, as
  `cancho-web` does on a refused declaration (`always_headers`, `error_form`): the program's mistake, found
  at start-up. A program whose patterns come from its configuration asks `pattern_take(heap, &s, node,
  pattern)` first: 0, or the code, which `rule(code)` names.

### 15.4 Checked

* **Unit tests** (`cancho test tests/schema_test.cho src/*.cho --std`, 43 in all, 7 of them §15's): unanchored search and anchors anywhere; classes, quantifiers, groups and empty loops; the
  ECMA-262 meanings where engines differ (`\d` on `٣`, `\w` on `é`, `\s` on U+00A0 and U+3000 but not
  U+200B, `.` on `\r` and U+2028, `$` before a final `\n`) and code points (`^.$` on `😀`); a body's
  escapes; 58 refusals, each by its tag, and 7 patterns at the edges of the limits taken; linear time; the order
  of errors; the document, with and without `forbid_nul`.
* **The differential test** gives half of the plain string nodes a random pattern of the subset (literals,
  `.`, classes, the six class escapes, groups, alternation, every quantifier, anchors at the ends and,
  rarely, in the middle) and makes most of their texts from the pattern; the reference is `jsonschema`
  with its `pattern` keyword run by Python's `re` with `re.ASCII`, which is where Python and ECMA-262
  differ on `\d` and `\w` (the docstring lists it, with why `\s`, `.` and `$` need no bend: the alphabets
  hold none of the characters where they differ). A pattern the library refuses is dropped before the run
  (`pattern_take`). 24 seeds of 250 cases agree, with 952 patterns among them (2,010 of the 6,000 documents invalid), none refused
  (`for s in $(seq 1 24); do python3 tests/differential.py --cases 250 --seed $s; done`).
* **Outside the repository**, the same generator against Python's `re` directly, 3,200 patterns times 8
  texts each, `check_text` against `re.search`: no disagreement.
* **Mutants, 31, each caught** (by the unit tests; a script outside the repository applies each to a copy
  and counts it caught when `cancho test` exits non-zero, else when the differential test does on seed 1 or
  2): the pattern not consulted for a body, or for a text; the code's name; the pattern not written; no
  `allOf` beside `forbid_nul`; the search anchored (the start not added at each step); no acceptance at the
  end; `^` true after the first step; the interval search one off; `.` taking U+000D; `\s` without
  U+00A0; `\w` without `_`; a negated class keeping its first low end; one optional copy too many; one
  required copy too few; `\1` not a back-reference; lookaround called unsupported; a count past the cap
  taken; one group level fewer; 1,025 bytes taken; a body's `\n` read as `n`; a body's surrogate pair one
  off; a second pattern taken; a lazy `?` not read; `[]` taken; `\x` reading one digit; a pattern's
  surrogate pair not combined; the DFA cap raised; `$` not followed in the closure; a range's high end not
  cut; the compiler's steps not counted. Two first survived and were answered by tests (`\s` on U+00A0:
  the test meant to use it held a plain space; the count cap: `(?:){1001}` is refused by it alone). A third
  survivor was dead code -- a second check for a quantifier on a quantifier, which `parse_atom` already
  refuses -- and was removed.

### 15.5 Files

`src/schema.cho` would pass 2,000 lines with the engine and the names in it, so the module is three files:
`src/schema.cho` (the builder, the validator, pointers, `problem+json`), `src/pattern.cho` (the engine) and
`src/document.cho` (names, the cycle check, and the JSON Schema writer, moved there from `src/schema.cho` by
§16). The last two start with `module schema;` and have no imports of their own. *Measured:* the compiler
takes a module written across files (`cancho test` with all three given). A store is published from one
file, so `scripts/publish.sh` joins them (`src/schema.cho`, then the others without their `module` line)
and publishes that, as `cancho-web`'s `scripts/publish.sh` does for its three; `scripts/publish.sh --check`
is CI's step. **What consumers change:** a command that names `src/schema.cho` names all three files
(`src/*.cho`); one that builds from the store (`vcs lock`, `vcs fetch`) changes nothing but its lock, which
every change to the source changes anyway (README, "Using it in another project"). `cancho-web` names no
file of this repository: it locks and fetches the store (`scripts/build.sh`, `scripts/publish.sh`,
`deps/schema.lock`).

## 16. Names: `$ref`, `$defs`, and a node that contains itself

A node can be given a name. Where another node holds a named node, the JSON Schema refers to it instead of
writing it again, and the document lists it once:

```
let (s2, item) = schema.new_object(heap, s1, true);
s = schema.add_def(heap, s2, item, "item");
// ... `item` used as a field of `note` and as the item of an array ...
schema.json_schema(heap, &s, note)
// {"type":"object","properties":{"a":{"$ref":"#/$defs/item"},"b":{"type":"array","items":{"$ref":"#/$defs/item"}}},
//  ...,"$defs":{"item":{"type":"object",...}}}
```

### 16.1 The API

| | |
|---|---|
| `add_def(heap, s, node, name) -> Schema` | name `node`; traps on a refusal (below), as `add_pattern` does |
| `def_take(&s, node, name) -> int` | 0 if `add_def` would take it, else the code `rule` names |
| `def_count(&s)`, `def_node(&s, i)`, `def_name(&s, i)` | the names, in the order they were added |
| `cycle_take(heap, &s, root) -> int` | 0 if `root`'s document can be written, else `schema.node` or `schema.def.cycle` |
| `json_schema(heap, &s, root)` | as before; a named node below `root` is `{"$ref":"#/$defs/<name>"}`, and `$defs` lists the named nodes `root` reaches |
| `json_schema_under(heap, &s, root, prefix)` | a named node below `root` is `{"$ref":"<prefix><name>"}`, and no `$defs`: for a document that holds the names itself |

* **Refusals**, each with its tag: `schema.node` (not a node), `schema.def.name` (empty, or a character
  outside `A-Z a-z 0-9 . _ -`), `schema.def.duplicate` (another node has the name), `schema.def.twice` (the
  node has a name already). *Choice:* the name rule is OpenAPI 3.1's for the keys of `components`
  (`^[a-zA-Z0-9\.\-_]+$`), so one name serves `$defs` and `components/schemas`, and neither a JSON Pointer
  (`~`, `/`) nor a URI fragment (`#`, `%`, space) has to escape it.
* **The root is written out**, named or not, so `json_schema` of a named node is a document in its own
  right. **`$defs` lists** the named nodes reachable from the root by one edge or more (an array's item, an
  object's fields' nodes), in the order they were named -- the root itself only if it contains itself. A
  name nothing reaches is left out, and a schema with no names writes the bytes it wrote before this slice
  (the examples' recorded output is unchanged).
* **Validation does not change.** It follows the body, as it always did; a reference is a fact of the
  document, not of the checking. So an error inside a named node has the pointer of the value, wherever the
  node is used (`/b/1/n`), and a slot of a field in a node used twice -- or a node inside itself -- holds the
  last value validated, the innermost, as a node used twice already did.

### 16.2 Recursion: taken through a name, refused without one

*Choice:* a node that contains itself is **taken** when a name lies on the way round, and **refused**
(`schema.def.cycle`) when none does. The builder could always make a cycle -- `add_field(heap, s, obj, "next",
obj, false)` -- and before this slice `json_schema` of one wrote deeper until `std.json`'s writer, which
traps on nesting past 60, stopped it (*measured:* a program that writes the document of that node exits 3,
a trap, at `ab15474`, and exits 3 now, at `cycle_take`'s refusal). The trap stays; what the slice adds is a
rule with a tag, and a function that asks before. Why recursion is taken rather than refused outright:

* **Validation is bounded already.** It walks the document, one level of the body per step into the schema,
  and the document's depth is bounded by `std.json`, which refuses nesting past 128 (*read:* `max_depth()`
  in `std/json.cho` at `f4ead824`). *Measured* (`test_a_tree_of_trees_validates_to_the_depth_of_the_body`):
  64 levels of `{"name":..,"children":[..]}`, 127 deep, are parsed and validated to the bottom, and the
  error at the innermost name has its pointer, 127 segments long. No depth limit of the schema's own is
  needed, so there is none.
* **A document is finite through a name**: the writer stops at a named node and writes a `$ref`, so what it
  writes is bounded by the longest unnamed path, which a cycle check makes finite. Without a name, there is
  nothing to stop at; so `cycle_take` refuses, and `json_schema` and `json_schema_under` trap on what it
  refuses (the program's mistake, found when the document is first written, before it is served).
* **Trees are what an API returns**: a comment and its replies, a folder and its folders. Refusing them
  would leave the declaration unable to say what the endpoint does.

`cycle_take` is a depth-first search from `root`: the nodes reachable from it are marked, and from each
unnamed one a search through unnamed nodes looks for one already on its path. Its cost is that of the
schema, not of a request: O((nodes + edges) x names).

### 16.3 OpenAPI, and what `cancho-web` would change

*Read* (`cancho-web` at `9e6c864`, `src/openapi.cho`): it writes each component under `components/schemas`
with `schema.json_schema`, and writes a component used as a request or response body as
`{"$ref":"#/components/schemas/<Name>"}` (`web.component(api, name, node)`, `comp_of`); a component used
*inside* another schema is written out there. A `$ref` is resolved against the document it is in, and in
OpenAPI 3.1 that is the OpenAPI document, not the schema object: a `#/$defs/item` written inside
`components/schemas/Note` would point at the OpenAPI root's `$defs`, which is not there. So for OpenAPI the
names belong in `components/schemas` and the references say `#/components/schemas/<name>`:
`json_schema_under(heap, &s, node, "#/components/schemas/")`.

**`cancho-web` needs no change for what it does now**: an application that names nothing gets the bytes it got
before (its unit suites and end-to-end tests pass against this store, §16.4). **To use names it would
change** (described here, not made): write each fragment with `json_schema_under(..., "#/components/schemas/")`
instead of `json_schema`; list every name (`def_count`, `def_node`, `def_name`) under `components/schemas`,
written the same way; and settle what a `web.component` is beside a name -- either `web.component` calls
`add_def` (one list, and a component nested in another becomes a `$ref` too), or a clash between a component
and a name is refused at declaration with a tag of its own. Then re-lock `deps/schema.lock` and move
`SCHEMA_REV` in `ci.yml`, as every change here needs.

### 16.4 Checked

* **Unit tests** (`cancho test tests/schema_test.cho src/*.cho --std`, 43 in all, 7 of them §16's): a named
  node written once and referred to, an unreached name left out, a named root written out; pointers inside
  a named node; a tree of trees validated 127 deep, and its document; the slot of a recursive field; a cycle
  with no name refused from the node, its array and an object above it, taken once the array is named;
  `def_take`'s refusals by tag; `json_schema_under`.
* **The differential test** names three in ten objects and one in ten of other nodes, uses a named node
  again where a field or an array's item would be (one time in ten), and lets a field below a named object
  refer back to it (one time in five, as an optional field or as an array that may be empty, so a document
  can stop); the program declares each node once, an object before its fields. The JSON Schema it writes
  must equal the generator's (`$ref` and `$defs` included), and `jsonschema` must give it the verdict the
  library gave -- the reference resolves `$ref` itself. 24 seeds of 250 cases agree, with 1,326 names among
  them, 170 schemas that contain themselves, and 929 references followed while making the documents
  (2,034 of the 6,000 invalid) (`for s in $(seq 1 24); do python3 tests/differential.py --cases 250 --seed $s; done`).
* **`cancho-web` against this store** (a copy of it at `9e6c864`, its compiler `cb0d734b`, `deps/schema.lock`
  locked again with the same names against this `.cancho-vcs`): its four unit suites (`cancho test
  tests/<suite>_test.cho src/*.cho build/deps/*.cho --std`: 4, 4, 7 and 41 tests) and `cancho fmt --check`
  pass, and so do `tests/e2e.py` (35, 8 skipped: they need PostgreSQL), `tests/guarded_e2e.py` (10),
  `tests/mounted_e2e.py` (10; Schemathesis 534 requests) and `tests/formed_e2e.py` (15; 676 and 638). The
  PostgreSQL variants were not run.
* **Mutants, 26, each caught by the unit tests** (the same script as §15.4; §15.4's 31, run again after the
  writer moved to `src/document.cho`, are still caught): an empty name taken; `-` refused; `/` taken; `~`
  taken; the name check skipped; a duplicate name taken; a second name for the first named node taken; the
  node one past the end taken; `twice` given `duplicate`'s code; the cycle tag misspelled; `def_count` with
  the wrong width; `def_node` reading the offset; a name's text one byte short; a name's text read from the
  start of the pool; a named child written out instead of referred to; the prefix ignored; every name listed
  under `$defs`; the root counted as reached; `$defs` left out when there is one name; no `$defs` key when a
  name is reached; an array's item not reached; a field's node not reached; the first name not breaking a
  cycle; a node on the path not seen as a cycle; a cycle through an array missed; `cycle_take`'s root range
  one off. *Not a mutant:* the check `json_schema` makes before writing -- without it, a cycle with no name
  still traps, in the writer at nesting 60 (§16.2), so no test can tell the two apart.
