/**
 * @typedef {'new' | 'learning' | 'review' | 'relearning'} CardState
 */

/**
 * @typedef {'all' | 'due' | 'new' | 'learning' | 'review'} CardStatusFilter
 */

/**
 * @typedef {'due' | 'newest' | 'front' | 'lapses'} CardSortOrder
 */

/**
 * @typedef {Object} CardPage
 * @property {Card[]} items - Cards in the requested page slice.
 * @property {number} total - Total cards matching the active filters.
 * @property {number} limit - Page size used by the server.
 * @property {number} offset - Zero-based row offset used by the server.
 */

/**
 * @typedef {Object} Deck
 * @property {number} id - Unique SQLite deck row ID.
 * @property {string} name - Display name of the deck.
 * @property {number} cardCount - Total cards belonging to this deck.
 * @property {number} dueCount - Number of cards currently due in this deck.
 * @property {number} createdAt - Unix timestamp (seconds) when created.
 * @property {number} updatedAt - Unix timestamp (seconds) when last updated.
 */

/**
 * @typedef {Object} Card
 * @property {number} id - Unique SQLite card row ID.
 * @property {number} deckId - Foreign key referencing {@link Deck.id}.
 * @property {string} deckName - Joined display name of the card's deck.
 * @property {string} front - Prompt shown before reveal.
 * @property {string} hint - Optional reading or pronunciation shown on reveal.
 * @property {string} back - Answer or meaning shown on reveal.
 * @property {CardState} state - Current SRS scheduling state.
 * @property {number} easeFactor - Current SM-2 ease multiplier.
 * @property {number} intervalSeconds - Current scheduled interval in seconds.
 * @property {number} repetitions - Consecutive successful review count.
 * @property {number} lapses - Number of times forgotten from review state.
 * @property {number} dueAt - Unix timestamp (seconds) when the card is next due.
 * @property {number} createdAt - Unix timestamp (seconds) when created.
 * @property {number} updatedAt - Unix timestamp (seconds) when last updated.
 */

/**
 * @typedef {Object} CardInput
 * @property {string} front - Prompt text.
 * @property {string} [hint] - Optional hint/reading.
 * @property {string} back - Answer text.
 * @property {number} [deckId] - Existing deck ID.
 * @property {string} [deck] - Optional deck name (auto-created if not found).
 */

/**
 * @typedef {Object} CollectionStats
 * @property {number} totalCards - Total cards in the database.
 * @property {number} dueCards - Cards currently due for review.
 * @property {number} newCards - Cards never reviewed.
 * @property {number} learningCards - Cards in learning or relearning steps.
 * @property {number} reviewCards - Graduated review cards.
 * @property {number} reviewedToday - Number of reviews logged since midnight.
 * @property {Deck[]} decks - All decks with per-deck counts.
 */

/**
 * Performs a JSON request against the local FlashDrop REST API.
 *
 * @template T
 * @param {string} url - Relative API path (e.g. "/api/cards").
 * @param {RequestInit} [options] - Fetch options.
 * @returns {Promise<T>} Parsed JSON payload.
 */
async function apiRequest(url, options = {}) {
  const res = await fetch(url, {
    headers: { 'Content-Type': 'application/json', ...(options.headers || {}) },
    ...options,
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    throw new Error(data.error || `Request failed (${res.status})`);
  }
  return /** @type {T} */ (data);
}

/**
 * Alpine.js root component for managing the FlashDrop flashcard collection and decks.
 *
 * @returns {Record<string, any>} Reactive Alpine component state and actions.
 */
function flashDropApp() {
  return {
    /** @type {string} */
    version: '',
    /** @type {Deck[]} */
    decks: [],
    /** @type {Card[]} */
    cards: [],
    /** @type {number} */
    totalCards: 0,
    /** @type {number} */
    page: 1,
    /** @type {number} */
    pageSize: 50,
    /** @type {number} */
    selectedIndex: -1,
    /** @type {number} */
    _cardsReqId: 0,
    /** @type {CollectionStats} */
    stats: {
      totalCards: 0,
      dueCards: 0,
      newCards: 0,
      learningCards: 0,
      reviewCards: 0,
      reviewedToday: 0,
      decks: [],
    },
    /** @type {{ deckId: string, q: string, status: CardStatusFilter, sort: CardSortOrder }} */
    filters: { deckId: '', q: '', status: 'all', sort: 'due' },

    /** @type {boolean} */
    drawerOpen: false,
    /** @type {'create' | 'edit'} */
    drawerMode: 'create',
    /** @type {{ id: number | null, front: string, hint: string, back: string, deckId: string }} */
    drawerForm: { id: null, front: '', hint: '', back: '', deckId: '' },
    /** @type {Card | null} */
    activeDrawerCard: null,
    /** @type {boolean} */
    savingDrawer: false,

    /** @type {string} */
    newDeckName: '',
    /** @type {boolean} */
    loading: false,
    /** @type {boolean} */
    importModalOpen: false,
    /** @type {boolean} */
    importDragging: false,
    /** @type {string} */
    importDeck: 'Default',
    /** @type {string} */
    importText: '',
    /** @type {boolean} */
    shortcutsModalOpen: false,
    /** @type {string} */
    toastMessage: '',
    /** @type {boolean} */
    toastIsError: false,
    /** @type {number | null} */
    _toastTimer: null,

    /**
     * Loads app health, stats, decks, and initial card list.
     * @returns {Promise<void>}
     */
    async init() {
      await Promise.all([this.loadHealth(), this.refreshAll()]);
      await this.openEditFromRoute();
    },

    /**
     * If the page was opened at `/cards/:id/edit` (e.g. from the floating pill's Option+Edit button),
     * opens that card in the slide-over drawer and scrolls its row into view if on the current page.
     * @returns {Promise<void>}
     */
    async openEditFromRoute() {
      const match = window.location.pathname.match(/^\/cards\/(\d+)\/edit\/?$/);
      if (!match) return;

      const cardId = Number(match[1]);
      if (!Number.isFinite(cardId) || cardId <= 0) {
        this.syncUrlPath('/');
        return;
      }

      const idx = this.cards.findIndex((c) => c.id === cardId);
      let card = idx !== -1 ? this.cards[idx] : null;
      if (!card) {
        try {
          card = await apiRequest(`/api/cards/${cardId}`);
        } catch {
          this.syncUrlPath('/');
          this.showToast(`Card #${cardId} not found`, true);
          return;
        }
      } else {
        this.selectedIndex = idx;
      }

      this.startEdit(card);
      this.$nextTick(() => {
        const row = document.querySelector('tr.row-editing');
        row?.scrollIntoView({ block: 'center', behavior: 'smooth' });
      });
    },

    /**
     * Updates the browser URL path without reloading the page.
     * @param {string} path - Target pathname (e.g. "/" or "/cards/1/edit").
     */
    syncUrlPath(path) {
      if (window.history.replaceState && window.location.pathname !== path) {
        window.history.replaceState({}, '', path);
      }
    },

    /**
     * Fetches the local server health and version string.
     * @returns {Promise<void>}
     */
    async loadHealth() {
      try {
        /** @type {{ ok: boolean, version: string }} */
        const data = await apiRequest('/api/health');
        this.version = data.version || '';
      } catch {
        // Ignore version lookup failure on startup.
      }
    },

    /**
     * Refreshes collection stats, decks, and the filtered card list.
     * @returns {Promise<void>}
     */
    async refreshAll() {
      await this.loadStats();
      await this.loadCards();
    },

    /**
     * Fetches aggregate collection statistics and deck summaries from the API.
     * @returns {Promise<void>}
     */
    async loadStats() {
      try {
        this.stats = await apiRequest('/api/stats');
        this.decks = this.stats.decks || [];
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /** @returns {number} */
    get totalPages() {
      return Math.max(1, Math.ceil(this.totalCards / this.pageSize));
    },

    /** @returns {number} */
    get pageStart() {
      if (this.totalCards === 0) return 0;
      return (this.page - 1) * this.pageSize + 1;
    },

    /** @returns {number} */
    get pageEnd() {
      return Math.min(this.totalCards, (this.page - 1) * this.pageSize + this.cards.length);
    },

    /**
     * Fetches a page of cards matching the active deck, status, sort, and search filters.
     * @returns {Promise<void>}
     */
    async loadCards() {
      const reqId = ++this._cardsReqId;
      this.loading = true;
      try {
        const params = new URLSearchParams();
        if (this.filters.deckId) params.set('deckId', this.filters.deckId);
        if (this.filters.q.trim()) params.set('q', this.filters.q.trim());
        if (this.filters.status && this.filters.status !== 'all') {
          params.set('status', this.filters.status);
        }
        if (this.filters.sort && this.filters.sort !== 'due') {
          params.set('sort', this.filters.sort);
        }
        params.set('limit', String(this.pageSize));
        params.set('offset', String((this.page - 1) * this.pageSize));

        /** @type {CardPage} */
        const res = await apiRequest(`/api/cards?${params.toString()}`);
        if (reqId !== this._cardsReqId) return;

        this.totalCards = res.total;
        if (res.items.length === 0 && res.total > 0 && this.page > 1) {
          this.page = Math.max(1, Math.ceil(res.total / this.pageSize));
          await this.loadCards();
          return;
        }
        this.cards = res.items;
        if (this.selectedIndex >= this.cards.length) {
          this.selectedIndex = this.cards.length - 1;
        }
      } catch (err) {
        if (reqId === this._cardsReqId) {
          this.showToast(err.message, true);
        }
      } finally {
        if (reqId === this._cardsReqId) {
          this.loading = false;
        }
      }
    },

    /**
     * Resets pagination to page 1 when any filter or sort changes and reloads cards.
     * @returns {Promise<void>}
     */
    async onFilterChange() {
      this.page = 1;
      this.selectedIndex = -1;
      await this.loadCards();
    },

    /**
     * Sets the status filter directly (e.g. from stats strip or number hotkeys).
     * @param {CardStatusFilter} status - Status filter key.
     * @returns {Promise<void>}
     */
    async setStatusFilter(status) {
      if (this.filters.status === status) return;
      this.filters.status = status;
      await this.onFilterChange();
    },

    /**
     * Resets pagination to page 1 when the page size changes and reloads cards.
     * @returns {Promise<void>}
     */
    async onPageSizeChange() {
      this.page = 1;
      this.selectedIndex = -1;
      await this.loadCards();
    },

    /**
     * Navigates to a specific page and scrolls the cards panel into view if scrolled past.
     * @param {number} nextPage - 1-based page number.
     * @returns {Promise<void>}
     */
    async setPage(nextPage) {
      const clamped = Math.max(1, Math.min(this.totalPages, nextPage));
      if (clamped === this.page) return;
      this.page = clamped;
      this.selectedIndex = -1;
      await this.loadCards();
      this.$nextTick(() => {
        const panel = this.$refs.cardsPanel;
        if (panel && panel.getBoundingClientRect().top < 0) {
          panel.scrollIntoView({ block: 'start', behavior: 'smooth' });
        }
      });
    },

    /**
     * Selects a deck filter (empty string shows all decks) and reloads cards.
     * @param {string} deckId - Stringified deck ID or empty string.
     * @returns {Promise<void>}
     */
    async selectDeckFilter(deckId) {
      this.filters.deckId = deckId;
      this.page = 1;
      this.selectedIndex = -1;
      await this.loadCards();
    },

    /**
     * Global keyboard shortcut dispatcher.
     * @param {KeyboardEvent} event - Window keydown event.
     */
    handleGlobalKeydown(event) {
      const target = /** @type {HTMLElement | null} */ (event.target);
      const isEditable = Boolean(
        target && (
          target.tagName === 'INPUT' ||
          target.tagName === 'TEXTAREA' ||
          target.tagName === 'SELECT' ||
          target.isContentEditable
        )
      );

      if (event.key === 'Escape') {
        if (this.shortcutsModalOpen) {
          this.shortcutsModalOpen = false;
        } else if (this.importModalOpen) {
          this.importModalOpen = false;
          this.importDragging = false;
        } else if (this.drawerOpen) {
          this.closeDrawer();
        } else if (isEditable && target) {
          target.blur();
        }
        return;
      }

      if (isEditable || event.metaKey || event.ctrlKey || event.altKey) {
        return;
      }

      if (event.key === '?') {
        event.preventDefault();
        this.shortcutsModalOpen = !this.shortcutsModalOpen;
        return;
      }

      // Block background shortcuts while any overlay is open.
      if (this.shortcutsModalOpen || this.importModalOpen || this.drawerOpen) {
        return;
      }

      switch (event.key) {
        case '/':
          event.preventDefault();
          this.$refs.searchInput?.focus();
          this.$refs.searchInput?.select();
          break;
        case 'n':
          event.preventDefault();
          this.openNewCardDrawer();
          break;
        case 'i':
          event.preventDefault();
          this.openImportModal();
          break;
        case 'p':
          event.preventDefault();
          this.triggerPopup();
          break;
        case 'j':
        case 'ArrowDown':
          if (this.cards.length > 0) {
            event.preventDefault();
            this.moveSelection(1);
          }
          break;
        case 'k':
        case 'ArrowUp':
          if (this.cards.length > 0) {
            event.preventDefault();
            this.moveSelection(-1);
          }
          break;
        case 'Enter':
        case 'e':
          if (this.cards.length > 0) {
            event.preventDefault();
            const idx = this.selectedIndex >= 0 ? this.selectedIndex : 0;
            this.selectedIndex = idx;
            this.startEdit(this.cards[idx]);
          }
          break;
        case '[':
          if (this.page > 1) {
            event.preventDefault();
            this.setPage(this.page - 1);
          }
          break;
        case ']':
          if (this.page < this.totalPages) {
            event.preventDefault();
            this.setPage(this.page + 1);
          }
          break;
        case '1':
          this.setStatusFilter('all');
          break;
        case '2':
          this.setStatusFilter('due');
          break;
        case '3':
          this.setStatusFilter('new');
          break;
        case '4':
          this.setStatusFilter('learning');
          break;
        case '5':
          this.setStatusFilter('review');
          break;
      }
    },

    /**
     * Moves keyboard row highlight up or down and keeps the row visible.
     * @param {number} delta - +1 for next row, -1 for previous row.
     */
    moveSelection(delta) {
      if (this.cards.length === 0) return;
      if (this.selectedIndex < 0) {
        this.selectedIndex = delta > 0 ? 0 : this.cards.length - 1;
      } else {
        this.selectedIndex = Math.max(0, Math.min(this.cards.length - 1, this.selectedIndex + delta));
      }
      this.$nextTick(() => {
        document.querySelector('tr.row-selected')?.scrollIntoView({ block: 'nearest' });
      });
    },

    /**
     * Creates a new deck via `POST /api/decks`.
     * @returns {Promise<void>}
     */
    async createDeck() {
      const name = this.newDeckName.trim();
      if (!name) return;
      try {
        /** @type {Deck} */
        const created = await apiRequest('/api/decks', {
          method: 'POST',
          body: JSON.stringify({ name }),
        });
        this.newDeckName = '';
        this.showToast(`Deck "${created.name}" created`);
        await this.refreshAll();
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /**
     * Prompts for a new name and renames a deck via `PUT /api/decks/:id`.
     * @param {Deck} deck - Deck to rename.
     * @returns {Promise<void>}
     */
    async renameDeck(deck) {
      const next = prompt('Rename deck:', deck.name);
      if (!next || next.trim() === deck.name) return;
      try {
        await apiRequest(`/api/decks/${deck.id}`, {
          method: 'PUT',
          body: JSON.stringify({ name: next.trim() }),
        });
        this.showToast('Deck renamed');
        await this.refreshAll();
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /**
     * Deletes a deck and all of its cards after confirmation.
     * @param {Deck} deck - Deck to delete.
     * @returns {Promise<void>}
     */
    async deleteDeck(deck) {
      const warning = deck.cardCount > 0
        ? `Delete deck "${deck.name}" and its ${deck.cardCount} card(s)?`
        : `Delete empty deck "${deck.name}"?`;
      if (!confirm(warning)) return;
      try {
        await apiRequest(`/api/decks/${deck.id}`, { method: 'DELETE' });
        if (String(this.filters.deckId) === String(deck.id)) {
          this.filters.deckId = '';
        }
        this.showToast(`Deck "${deck.name}" deleted`);
        await this.refreshAll();
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /**
     * Opens the slide-over drawer in create mode, pre-selecting the active deck filter.
     */
    openNewCardDrawer() {
      const defaultDeckId = this.filters.deckId || (this.decks[0] ? String(this.decks[0].id) : '');
      this.drawerMode = 'create';
      this.activeDrawerCard = null;
      this.drawerForm = { id: null, front: '', hint: '', back: '', deckId: defaultDeckId };
      this.drawerOpen = true;
      this.syncUrlPath('/');
      this.$nextTick(() => {
        this.$refs.drawerFrontInput?.focus();
      });
    },

    /**
     * Opens the slide-over drawer in edit mode for a card.
     * @param {Card} card - Card to edit.
     */
    startEdit(card) {
      this.drawerMode = 'edit';
      this.activeDrawerCard = card;
      this.drawerForm = {
        id: card.id,
        front: card.front,
        hint: card.hint,
        back: card.back,
        deckId: String(card.deckId),
      };
      this.drawerOpen = true;
      this.syncUrlPath(`/cards/${card.id}/edit`);
      this.$nextTick(() => {
        this.$refs.drawerFrontInput?.focus();
      });
    },

    /**
     * Steps to the previous or next card on the current page while keeping the drawer open.
     * @param {number} delta - -1 for previous, +1 for next.
     */
    stepDrawerCard(delta) {
      if (this.drawerMode !== 'edit' || this.cards.length === 0) return;
      const current = this.selectedIndex >= 0
        ? this.selectedIndex
        : this.cards.findIndex((c) => c.id === this.drawerForm.id);
      const next = current + delta;
      if (next < 0 || next >= this.cards.length) return;
      this.selectedIndex = next;
      this.startEdit(this.cards[next]);
    },

    /**
     * Closes the slide-over drawer.
     */
    closeDrawer() {
      this.drawerOpen = false;
      this.activeDrawerCard = null;
      this.drawerForm = { id: null, front: '', hint: '', back: '', deckId: '' };
      this.syncUrlPath('/');
    },

    /**
     * Submits the slide-over drawer form (either creating or updating a card).
     * @returns {Promise<void>}
     */
    async submitDrawer() {
      if (this.savingDrawer) return;
      if (!this.drawerForm.front.trim() || !this.drawerForm.back.trim()) return;

      this.savingDrawer = true;
      try {
        const parsedDeckId = this.drawerForm.deckId ? Number(this.drawerForm.deckId) : undefined;
        /** @type {CardInput} */
        const payload = {
          front: this.drawerForm.front,
          hint: this.drawerForm.hint,
          back: this.drawerForm.back,
          ...(parsedDeckId ? { deckId: parsedDeckId } : { deck: 'Default' }),
        };

        if (this.drawerMode === 'edit' && this.drawerForm.id !== null) {
          /** @type {Card} */
          const updated = await apiRequest(`/api/cards/${this.drawerForm.id}`, {
            method: 'PUT',
            body: JSON.stringify(payload),
          });

          const idx = this.cards.findIndex((c) => c.id === updated.id);
          if (idx !== -1) {
            if (this.filters.deckId && String(updated.deckId) !== String(this.filters.deckId)) {
              this.cards.splice(idx, 1);
              this.totalCards = Math.max(0, this.totalCards - 1);
            } else {
              this.cards.splice(idx, 1, updated);
            }
          }
          this.closeDrawer();
          this.showToast('Card updated');
          await this.loadStats();
        } else {
          await apiRequest('/api/cards', {
            method: 'POST',
            body: JSON.stringify(payload),
          });
          this.closeDrawer();
          this.showToast('Card added');
          await this.refreshAll();
        }
      } catch (err) {
        this.showToast(err.message, true);
      } finally {
        this.savingDrawer = false;
      }
    },

    /**
     * Resets a card's SRS progress back to "new" and makes it immediately due.
     * @param {Card} card - Card to reset.
     * @returns {Promise<void>}
     */
    async resetCard(card) {
      try {
        /** @type {Card} */
        const updated = await apiRequest(`/api/cards/${card.id}/reset`, { method: 'POST' });
        const idx = this.cards.findIndex((c) => c.id === updated.id);
        if (idx !== -1) {
          const excludedByStatus = this.filters.status === 'learning' || this.filters.status === 'review';
          if (excludedByStatus) {
            this.cards.splice(idx, 1);
            this.totalCards = Math.max(0, this.totalCards - 1);
          } else {
            this.cards.splice(idx, 1, updated);
          }
        }
        if (this.activeDrawerCard && this.activeDrawerCard.id === updated.id) {
          this.activeDrawerCard = updated;
        }
        this.showToast('Card reset to due now');
        await this.loadStats();
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /**
     * Permanently deletes a card after user confirmation.
     * @param {Card} card - Card to delete.
     * @returns {Promise<void>}
     */
    async deleteCard(card) {
      if (!confirm(`Delete "${card.front}"?`)) return;
      try {
        await apiRequest(`/api/cards/${card.id}`, { method: 'DELETE' });
        if (this.drawerOpen && this.drawerForm.id === card.id) {
          this.closeDrawer();
        }
        this.showToast('Card deleted');
        await this.refreshAll();
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /**
     * Requests the macOS app to pop up a review session immediately.
     * @returns {Promise<void>}
     */
    async triggerPopup() {
      try {
        /** @type {{ shown: boolean }} */
        const res = await apiRequest('/api/trigger', { method: 'POST' });
        this.showToast(res.shown ? 'Flashcard session popped up' : 'No cards are due right now', !res.shown);
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /**
     * Opens the bulk import modal, pre-selecting the active deck name if filtered.
     */
    openImportModal() {
      const selected = this.decks.find((d) => String(d.id) === String(this.filters.deckId));
      this.importDeck = selected ? selected.name : (this.decks[0]?.name || 'Default');
      this.importText = '';
      this.importDragging = false;
      this.importModalOpen = true;
    },

    /**
     * Reads a dropped, pasted, or selected text/JSON file into the bulk import textarea.
     * @param {File} file - File object to read as UTF-8 text.
     * @returns {Promise<void>}
     */
    async loadImportFile(file) {
      try {
        const text = await file.text();
        this.importText = text;
        this.showToast(`Loaded ${file.name}`);
      } catch (err) {
        this.showToast(`Failed to read ${file.name}: ${err.message}`, true);
      }
    },

    /**
     * Clears the drag highlight when dragging leaves the import modal bounds.
     * @param {DragEvent} event - Drag leave event.
     */
    handleImportDragLeave(event) {
      if (event.currentTarget === event.target) {
        this.importDragging = false;
      }
    },

    /**
     * Handles dropping a file onto the bulk import modal.
     * @param {DragEvent} event - Drop event containing dragged files.
     * @returns {Promise<void>}
     */
    async handleImportDrop(event) {
      this.importDragging = false;
      const file = event.dataTransfer?.files?.[0];
      if (!file) return;
      await this.loadImportFile(file);
    },

    /**
     * Handles pasting a file from the clipboard into the bulk import modal.
     * Plain text pastes are left untouched for the textarea.
     * @param {ClipboardEvent} event - Paste event.
     * @returns {Promise<void>}
     */
    async handleImportPaste(event) {
      const file = event.clipboardData?.files?.[0];
      if (!file) return;
      event.preventDefault();
      await this.loadImportFile(file);
    },

    /**
     * Handles selecting a file via the hidden file picker input.
     * @param {Event} event - Change event from the `<input type="file">`.
     * @returns {Promise<void>}
     */
    async handleImportFileInput(event) {
      const input = /** @type {HTMLInputElement} */ (event.target);
      const file = input.files?.[0];
      if (!file) return;
      await this.loadImportFile(file);
      input.value = '';
    },

    /**
     * Parses TSV lines or a JSON array from the bulk import textarea.
     * @returns {CardInput[]} Parsed card inputs ready to send to `/api/import`.
     */
    parsedImportPreview() {
      const raw = this.importText.trim();
      if (!raw) return [];

      if (raw.startsWith('[')) {
        try {
          const parsed = JSON.parse(raw);
          if (Array.isArray(parsed)) {
            return parsed
              .filter((c) => c && typeof c.front === 'string' && typeof c.back === 'string')
              .map((c) => ({
                front: c.front.trim(),
                hint: typeof c.hint === 'string' ? c.hint.trim() : '',
                back: c.back.trim(),
                deck: typeof c.deck === 'string' && c.deck.trim() ? c.deck.trim() : (this.importDeck || 'Default'),
              }))
              .filter((c) => c.front && c.back);
          }
        } catch {
          return [];
        }
      }

      /** @type {CardInput[]} */
      const items = [];
      for (const line of raw.split(/\r?\n/)) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        const cols = trimmed.split('\t').map((s) => s.trim());
        if (cols.length >= 3 && cols[0] && cols[2]) {
          items.push({ front: cols[0], hint: cols[1], back: cols[2], deck: this.importDeck || 'Default' });
        } else if (cols.length === 2 && cols[0] && cols[1]) {
          items.push({ front: cols[0], hint: '', back: cols[1], deck: this.importDeck || 'Default' });
        }
      }
      return items;
    },

    /**
     * Submits the parsed bulk import cards to `/api/import`.
     * @returns {Promise<void>}
     */
    async submitImport() {
      const cards = this.parsedImportPreview();
      if (cards.length === 0) return;
      try {
        /** @type {{ imported: number }} */
        const res = await apiRequest('/api/import', {
          method: 'POST',
          body: JSON.stringify({ cards }),
        });
        this.importModalOpen = false;
        this.showToast(`Imported ${res.imported} card(s)`);
        await this.refreshAll();
      } catch (err) {
        this.showToast(err.message, true);
      }
    },

    /**
     * Formats a Unix timestamp (seconds) as a human-readable relative due label.
     * @param {number} dueAtSeconds - Unix timestamp in seconds.
     * @returns {string} Relative label such as "Now", "in 10m", or "in 6d".
     */
    formatDue(dueAtSeconds) {
      const diff = dueAtSeconds - Math.floor(Date.now() / 1000);
      if (diff <= 0) return 'Now';
      if (diff < 60) return `in ${diff}s`;
      if (diff < 3600) return `in ${Math.round(diff / 60)}m`;
      if (diff < 86400) return `in ${Math.round(diff / 3600)}h`;
      return `in ${Math.round(diff / 86400)}d`;
    },

    /**
     * Displays a transient toast notification in the bottom-right corner.
     * @param {string} message - Toast text.
     * @param {boolean} [isError=false] - Whether to style the toast as an error.
     */
    showToast(message, isError = false) {
      this.toastMessage = message;
      this.toastIsError = isError;
      if (this._toastTimer) clearTimeout(this._toastTimer);
      this._toastTimer = window.setTimeout(() => {
        this.toastMessage = '';
      }, 2800);
    },
  };
}
