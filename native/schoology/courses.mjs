export function filterCourse(items, query) {
  const courses = [
    [/ap lang|english|language|composition/i, /english|lang/i],
    [/psych|psychology/i, /psych/i],
    [/precalc|pre-calc|pre calc|math/i, /precalc|pre-calc/i],
    [/history|world history/i, /history/i],
    [/orchestra|symphony/i, /orchestra/i],
    [/study hall/i, /study hall/i]
  ];

  for (const [pattern, course] of courses) {
    if (pattern.test(query))
      return items.filter(a => course.test(a.course));
  }

  return items;
}
