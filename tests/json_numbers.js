// Exercise decimal boundaries in both one-byte and two-byte JSON sources.
(function () {
    for (const n of [0, -0, 9, 99, 999, 1000, 1001, 9999, 10000, 99999999,
                     999999999, 1000000000, 2147483648, 1.2345, 1234.5, 1e40]) {
        for (const value of [n, -n]) {
            const text = Object.is(value, -0) ? '-0' : String(value);
            for (const source of [text, text + ' ', text + '\n']) {
                if (!Object.is(JSON.parse(source), value))
                    throw Error('number mismatch ' + source);
            }
            for (const label of ['key', '数']) {
                const parsed = JSON.parse('{"' + label + '":' + text + '}');
                if (!Object.is(parsed[label], value))
                    throw Error('field mismatch ' + text);
            }
        }
    }
    for (const input of ['-', '01', '-01', '1234.', '1234e', '1234e+', '1234x', '1234３']) {
        try {
            JSON.parse(input);
        } catch (error) {
            if (error instanceof SyntaxError) continue;
            throw error;
        }
        throw Error('accepted invalid number ' + input);
    }
    for (let length = 0; length <= 40; ++length) {
        const value = 'a'.repeat(length) + '"\\\n';
        if (JSON.parse(JSON.stringify(value)) !== value)
            throw Error('string mismatch ' + length);
    }
})();
