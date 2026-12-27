# AIL Syntax Draft — 0.1.0

Status: provisional. This file defines examples and an initial grammar direction, not a complete parser specification.

## Lexical conventions
- Source encoding: UTF-8.
- Identifiers begin with a letter or underscore; continue with letters, digits, or underscores.
- Keywords are lowercase.
- Strings use double quotes.
- Numbers use decimal notation initially.
- Whitespace separates tokens.
- In the current compiler slice, a newline separates statements when outside parentheses.
- Newlines inside parentheses do not end an expression.
- Semicolons are not supported yet; do not use them as statement terminators.
- Do not assume multiline expressions are accepted outside parentheses.
- Braces delimit blocks.
- Comments use `// comment`.
- Semicolons are not required in ordinary statements.

## Initial keywords (provisional)
`project`, `use`, `fn`, `return`, `let`, `const`, `if`, `else`, `while`, `for`, `true`, `false`, `entity`.

## Declarations
```ail
project "Demo"
use math

const gravity: number = 9.81
speed = 4

fn add(a: number, b: number) -> number {
    return a + b
}
```

## Control flow
```ail
if speed > 0 {
    move()
} else {
    stop()
}
```

## Data declarations
```ail
entity Player {
    name: string = "Player"
    health: number = 100
}
```

Whether `entity` is a core construct is undecided.

## Statement boundary rule (v0)

The current parser uses a newline at parenthesis depth zero as an expression boundary. This is a temporary but explicit grammar rule. A later grammar version may replace it with a fully delimiter-driven statement grammar; that change requires a versioned spec and parser tests.

## Initial parser scope
The first parser should eventually support project declaration, imports, variable/constant declarations, primitive literals, arithmetic/comparison expressions, function declarations/calls, return statements, and if/else blocks.

Do not implement every example until the grammar and semantics are specified.
