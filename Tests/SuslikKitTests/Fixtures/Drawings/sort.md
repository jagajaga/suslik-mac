Quicksort repeats one move: **pick a pivot, then split the list around it.** Everything smaller goes to its left and everything larger goes to its right. After that split the pivot is in its final position for good, so you never touch it again.

```view
<title>One partition: the single move quicksort repeats</title>
<col gap="8">
<svg viewBox="0 0 360 172">
  <text x="310" y="24" text-anchor="middle" font-size="13" fill="violet">pivot</text>
  <rect x="35" y="32" width="32" height="32" rx="6" fill="grey/15" stroke="border"/>
  <rect x="72" y="32" width="32" height="32" rx="6" fill="grey/15" stroke="border"/>
  <rect x="109" y="32" width="32" height="32" rx="6" fill="grey/15" stroke="border"/>
  <rect x="146" y="32" width="32" height="32" rx="6" fill="grey/15" stroke="border"/>
  <rect x="183" y="32" width="32" height="32" rx="6" fill="grey/15" stroke="border"/>
  <rect x="220" y="32" width="32" height="32" rx="6" fill="grey/15" stroke="border"/>
  <rect x="257" y="32" width="32" height="32" rx="6" fill="grey/15" stroke="border"/>
  <rect x="294" y="32" width="32" height="32" rx="6" fill="violet/20" stroke="violet"/>
  <text x="51" y="53" text-anchor="middle" font-size="14" fill="text">6</text>
  <text x="88" y="53" text-anchor="middle" font-size="14" fill="text">3</text>
  <text x="125" y="53" text-anchor="middle" font-size="14" fill="text">8</text>
  <text x="162" y="53" text-anchor="middle" font-size="14" fill="text">1</text>
  <text x="199" y="53" text-anchor="middle" font-size="14" fill="text">5</text>
  <text x="236" y="53" text-anchor="middle" font-size="14" fill="text">2</text>
  <text x="273" y="53" text-anchor="middle" font-size="14" fill="text">7</text>
  <text x="310" y="53" text-anchor="middle" font-size="14" font-weight="600" fill="violet">4</text>
  <line x1="180" y1="72" x2="180" y2="98" stroke="muted" stroke-width="1.5"/>
  <path d="M174 92 L180 100 L186 92" fill="none" stroke="muted" stroke-width="1.5"/>
  <text x="192" y="90" font-size="13" fill="muted">one pass</text>
  <rect x="15" y="106" width="32" height="32" rx="6" fill="blue/15" stroke="blue"/>
  <rect x="52" y="106" width="32" height="32" rx="6" fill="blue/15" stroke="blue"/>
  <rect x="89" y="106" width="32" height="32" rx="6" fill="blue/15" stroke="blue"/>
  <rect x="145" y="106" width="32" height="32" rx="6" fill="green/20" stroke="green"/>
  <rect x="201" y="106" width="32" height="32" rx="6" fill="orange/15" stroke="orange"/>
  <rect x="238" y="106" width="32" height="32" rx="6" fill="orange/15" stroke="orange"/>
  <rect x="275" y="106" width="32" height="32" rx="6" fill="orange/15" stroke="orange"/>
  <rect x="312" y="106" width="32" height="32" rx="6" fill="orange/15" stroke="orange"/>
  <text x="31" y="127" text-anchor="middle" font-size="14" fill="text">3</text>
  <text x="68" y="127" text-anchor="middle" font-size="14" fill="text">1</text>
  <text x="105" y="127" text-anchor="middle" font-size="14" fill="text">2</text>
  <text x="161" y="127" text-anchor="middle" font-size="14" font-weight="600" fill="green">4</text>
  <text x="217" y="127" text-anchor="middle" font-size="14" fill="text">5</text>
  <text x="254" y="127" text-anchor="middle" font-size="14" fill="text">8</text>
  <text x="291" y="127" text-anchor="middle" font-size="14" fill="text">7</text>
  <text x="328" y="127" text-anchor="middle" font-size="14" fill="text">6</text>
  <text x="68" y="160" text-anchor="middle" font-size="13" fill="blue">smaller than 4</text>
  <text x="161" y="160" text-anchor="middle" font-size="13" fill="green">in place</text>
  <text x="272" y="160" text-anchor="middle" font-size="13" fill="orange">larger than 4</text>
</svg>
</col>
```

The two sides still aren't sorted inside. So you do the same thing to each side, and then to each side of those, until every piece has one element or none. By then every element has been a pivot or has ended up alone, so each one is where it belongs. The list is sorted without any merge step at the end.

Here is the same list going all the way, with the last element of each piece used as the pivot:

```view
<title>The whole sort: each pass locks more elements in place</title>
<svg viewBox="0 0 360 215">
  <text x="12" y="40" font-size="13" fill="muted">pass 1</text>
  <rect x="80" y="20" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="114" y="20" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="148" y="20" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="182" y="20" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="216" y="20" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="250" y="20" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="284" y="20" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="318" y="20" width="30" height="30" rx="6" fill="violet/20" stroke="violet"/>
  <text x="95" y="40" text-anchor="middle" font-size="14" fill="text">6</text>
  <text x="129" y="40" text-anchor="middle" font-size="14" fill="text">3</text>
  <text x="163" y="40" text-anchor="middle" font-size="14" fill="text">8</text>
  <text x="197" y="40" text-anchor="middle" font-size="14" fill="text">1</text>
  <text x="231" y="40" text-anchor="middle" font-size="14" fill="text">5</text>
  <text x="265" y="40" text-anchor="middle" font-size="14" fill="text">2</text>
  <text x="299" y="40" text-anchor="middle" font-size="14" fill="text">7</text>
  <text x="333" y="40" text-anchor="middle" font-size="14" fill="text">4</text>

  <text x="12" y="84" font-size="13" fill="muted">pass 2</text>
  <rect x="80" y="64" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="114" y="64" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="148" y="64" width="30" height="30" rx="6" fill="violet/20" stroke="violet"/>
  <rect x="182" y="64" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="216" y="64" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="250" y="64" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="284" y="64" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="318" y="64" width="30" height="30" rx="6" fill="violet/20" stroke="violet"/>
  <text x="95" y="84" text-anchor="middle" font-size="14" fill="text">3</text>
  <text x="129" y="84" text-anchor="middle" font-size="14" fill="text">1</text>
  <text x="163" y="84" text-anchor="middle" font-size="14" fill="text">2</text>
  <text x="197" y="84" text-anchor="middle" font-size="14" fill="text">4</text>
  <text x="231" y="84" text-anchor="middle" font-size="14" fill="text">5</text>
  <text x="265" y="84" text-anchor="middle" font-size="14" fill="text">8</text>
  <text x="299" y="84" text-anchor="middle" font-size="14" fill="text">7</text>
  <text x="333" y="84" text-anchor="middle" font-size="14" fill="text">6</text>

  <text x="12" y="128" font-size="13" fill="muted">pass 3</text>
  <rect x="80" y="108" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="114" y="108" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="148" y="108" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="182" y="108" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="216" y="108" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="250" y="108" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="284" y="108" width="30" height="30" rx="6" fill="grey/15" stroke="border"/>
  <rect x="318" y="108" width="30" height="30" rx="6" fill="violet/20" stroke="violet"/>
  <text x="95" y="128" text-anchor="middle" font-size="14" fill="text">1</text>
  <text x="129" y="128" text-anchor="middle" font-size="14" fill="text">2</text>
  <text x="163" y="128" text-anchor="middle" font-size="14" fill="text">3</text>
  <text x="197" y="128" text-anchor="middle" font-size="14" fill="text">4</text>
  <text x="231" y="128" text-anchor="middle" font-size="14" fill="text">5</text>
  <text x="265" y="128" text-anchor="middle" font-size="14" fill="text">6</text>
  <text x="299" y="128" text-anchor="middle" font-size="14" fill="text">7</text>
  <text x="333" y="128" text-anchor="middle" font-size="14" fill="text">8</text>

  <text x="12" y="172" font-size="13" fill="muted">sorted</text>
  <rect x="80" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="114" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="148" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="182" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="216" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="250" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="284" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <rect x="318" y="152" width="30" height="30" rx="6" fill="green/20" stroke="green"/>
  <text x="95" y="172" text-anchor="middle" font-size="14" fill="text">1</text>
  <text x="129" y="172" text-anchor="middle" font-size="14" fill="text">2</text>
  <text x="163" y="172" text-anchor="middle" font-size="14" fill="text">3</text>
  <text x="197" y="172" text-anchor="middle" font-size="14" fill="text">4</text>
  <text x="231" y="172" text-anchor="middle" font-size="14" fill="text">5</text>
  <text x="265" y="172" text-anchor="middle" font-size="14" fill="text">6</text>
  <text x="299" y="172" text-anchor="middle" font-size="14" fill="text">7</text>
  <text x="333" y="172" text-anchor="middle" font-size="14" fill="text">8</text>

  <rect x="12" y="194" width="12" height="12" rx="3" fill="violet/20" stroke="violet"/>
  <text x="30" y="205" font-size="13" fill="muted">pivot</text>
  <rect x="100" y="194" width="12" height="12" rx="3" fill="green/20" stroke="green"/>
  <text x="118" y="205" font-size="13" fill="muted">in final place</text>
  <rect x="228" y="194" width="12" height="12" rx="3" fill="grey/15" stroke="border"/>
  <text x="246" y="205" font-size="13" fill="muted">waiting</text>
</svg>
```

In pass 2, the 1 and the 3 end up alone next to pivot 2, and the 5 ends up alone next to pivot 6. An element that's alone is already done, which is why so much of the list turns green in one pass.

**How fast it is depends on the pivot:**

```view
<title>Good pivot vs bad pivot</title>
<grid cols="2" gap="10">
  <col pad="14" r="12" fill="green/10" stroke="green/40" gap="6">
    <text size="13" weight="600" color="green">Pivot near the middle</text>
    <text size="14">Each split halves the problem, so there are about log₂ n levels of passes.</text>
    <text size="13" color="muted">n log n: about 20 million comparisons for 1,000,000 items</text>
  </col>
  <col pad="14" r="12" fill="red/10" stroke="red/40" gap="6">
    <text size="13" weight="600" color="red">Pivot always the extreme</text>
    <text size="14">Each split removes only one element. This happens with a last-element pivot on a list that's already sorted.</text>
    <text size="13" color="muted">n²: about 500 billion comparisons for 1,000,000 items</text>
  </col>
</grid>
```

Real implementations avoid the bad case by choosing the pivot at random or as the median of the first, middle and last elements. With that fix, quicksort is usually the fastest general-purpose sort in practice. It sorts in place and only ever swaps neighbouring data, which suits memory caches well. It isn't stable, though: equal elements can end up in a different order than they started.

In Haskell the idea fits in one line (it copies lists rather than sorting in place):

```haskell
qsort (p:xs) = qsort [x | x <- xs, x < p] ++ [p] ++ qsort [x | x <- xs, x >= p]
qsort []     = []
```