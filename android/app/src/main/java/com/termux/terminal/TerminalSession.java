package com.termux.terminal;

/**
 * A terminal session: a shell on the router coupled to a terminal interface.
 * <p>
 * Rewritten for Doorman. Termux's own version runs a program on the phone; this one gets its
 * output through {@link #append(byte[], int)} and sends what is typed to a {@link Remote}.
 * Everything here runs on the main thread.
 */
public final class TerminalSession extends TerminalOutput {

    /** The other end. Its methods are called on the main thread and must not block. */
    public interface Remote {
        void send(byte[] data, int offset, int count);

        void resize(int columns, int rows);
    }

    private static final int TRANSCRIPT_ROWS = 4000;

    private final TerminalSessionClient mClient;
    private final byte[] mUtf8InputBuffer = new byte[5];

    private TerminalEmulator mEmulator;
    private Remote mRemote;
    private int mColumns = 80, mRows = 24;

    public TerminalSession(TerminalSessionClient client) {
        mClient = client;
    }

    /** What is typed goes to this remote; null while there is no connection. */
    public void setRemote(Remote remote) {
        mRemote = remote;
    }

    public int getColumns() {
        return mColumns;
    }

    public int getRows() {
        return mRows;
    }

    /** Inform the router of the new size and reflow or initialize the emulator. */
    public void updateSize(int columns, int rows, int cellWidthPixels, int cellHeightPixels) {
        mColumns = columns;
        mRows = rows;
        if (mEmulator == null) {
            mEmulator = new TerminalEmulator(this, columns, rows, cellWidthPixels, cellHeightPixels, TRANSCRIPT_ROWS, mClient);
        } else {
            mEmulator.resize(columns, rows, cellWidthPixels, cellHeightPixels);
        }
        if (mRemote != null) mRemote.resize(columns, rows);
    }

    /** Show output of the shell. */
    public void append(byte[] data, int count) {
        // Output can arrive before the view knows its size.
        if (mEmulator == null) updateSize(mColumns, mRows, 1, 1);
        mEmulator.append(data, count);
        mClient.onTextChanged(this);
    }

    public TerminalEmulator getEmulator() {
        return mEmulator;
    }

    @Override
    public void write(byte[] data, int offset, int count) {
        if (mRemote != null) mRemote.send(data, offset, count);
    }

    /** Write the Unicode code point to the terminal encoded in UTF-8. */
    public void writeCodePoint(boolean prependEscape, int codePoint) {
        if (codePoint > 1114111 || (codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
            // 1114111 (= 2**16 + 1024**2 - 1) is the highest code point, [0xD800,0xDFFF] is the surrogate range.
            throw new IllegalArgumentException("Invalid code point: " + codePoint);
        }

        int n = 0;
        if (prependEscape) mUtf8InputBuffer[n++] = 27;

        if (codePoint <= 0x7F) {
            mUtf8InputBuffer[n++] = (byte) codePoint;
        } else if (codePoint <= 0x7FF) {
            mUtf8InputBuffer[n++] = (byte) (0xC0 | (codePoint >> 6));
            mUtf8InputBuffer[n++] = (byte) (0x80 | (codePoint & 0x3F));
        } else if (codePoint <= 0xFFFF) {
            mUtf8InputBuffer[n++] = (byte) (0xE0 | (codePoint >> 12));
            mUtf8InputBuffer[n++] = (byte) (0x80 | ((codePoint >> 6) & 0x3F));
            mUtf8InputBuffer[n++] = (byte) (0x80 | (codePoint & 0x3F));
        } else {
            mUtf8InputBuffer[n++] = (byte) (0xF0 | (codePoint >> 18));
            mUtf8InputBuffer[n++] = (byte) (0x80 | ((codePoint >> 12) & 0x3F));
            mUtf8InputBuffer[n++] = (byte) (0x80 | ((codePoint >> 6) & 0x3F));
            mUtf8InputBuffer[n++] = (byte) (0x80 | (codePoint & 0x3F));
        }
        write(mUtf8InputBuffer, 0, n);
    }

    @Override
    public void titleChanged(String oldTitle, String newTitle) {
        mClient.onTitleChanged(this);
    }

    @Override
    public void onCopyTextToClipboard(String text) {
        mClient.onCopyTextToClipboard(this, text);
    }

    @Override
    public void onPasteTextFromClipboard() {
        mClient.onPasteTextFromClipboard(this);
    }

    @Override
    public void onBell() {
        mClient.onBell(this);
    }

    @Override
    public void onColorsChanged() {
        mClient.onColorsChanged(this);
    }

}
