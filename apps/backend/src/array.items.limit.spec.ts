import { hasMoreArrayItemsThan } from '@gitroom/helpers/utils/array.items.limit';

describe('hasMoreArrayItemsThan', () => {
  it('allows a body with as many items as the limit', () => {
    expect(hasMoreArrayItemsThan({ messages: [1, 2, 3] }, 3)).toBe(false);
  });

  it('counts nested arrays together', () => {
    expect(hasMoreArrayItemsThan({ a: [1, 2], b: { c: [[3], 4] } }, 4)).toBe(
      true
    );
  });

  it('does not count long strings, nor fail without a body', () => {
    expect(hasMoreArrayItemsThan({ file: 'x'.repeat(100_000) }, 1)).toBe(false);
    expect(hasMoreArrayItemsThan(undefined)).toBe(false);
  });

  it('does not overflow the stack with deep nesting', () => {
    let deep: unknown = [];
    for (let i = 0; i < 20_000; i++) {
      deep = { deep };
    }
    expect(hasMoreArrayItemsThan(deep)).toBe(false);
  });
});
