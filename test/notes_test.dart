import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:todo_app/notes.dart';

List<Item> build(String body) =>
    [for (final e in parseList(body)) Item(e.text, done: e.done, depth: e.depth)..focus = FocusNode()];

void main() {
  test('nested checklist round-trips through the note body', () {
    const body = '- [ ] Trip\n  - [x] Tickets\n  - [ ] Packing\n    - [ ] Charger\n- [ ] Call mom';
    expect(encodeList(build(body)), body);
  });

  test('plain text, bullets and tabs become list items', () {
    final items = parseList('Milk\n\n- Eggs\n\t• Brown\n* [not a box]');
    expect(items.map((e) => (e.text, e.depth)).toList(),
        [('Milk', 0), ('Eggs', 0), ('Brown', 1), ('[not a box]', 0)]);
  });

  test('checking a parent checks sub-items; last child checks the parent', () {
    final items = build('- [ ] A\n  - [ ] B\n  - [ ] C\n- [ ] D');
    setChecked(items, 0, true);
    expect(items.map((i) => i.done), [true, true, true, false]);
    setChecked(items, 1, false);
    expect(items.map((i) => i.done), [false, false, true, false]);
    setChecked(items, 1, true);
    expect(items[0].done, isTrue);
  });

  test('subtree bounds and normalize', () {
    final items = build('- [ ] A\n  - [ ] B\n    - [ ] C\n- [ ] D');
    expect(subtreeEnd(items, 0), 3);
    expect(parentOf(items, 2), 1);
    items.removeAt(0);
    normalize(items);
    expect(items.map((i) => i.depth), [0, 1, 0]);
  });
}
