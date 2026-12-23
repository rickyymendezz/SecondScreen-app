package main

import "sync"

// queue holds byte pieces in order. Adding never waits, so a slow reader can't
// hold up the cable. The iPad's flow control keeps it small.
type queue struct {
	mu     sync.Mutex
	ready  sync.Cond
	items  [][]byte
	closed bool
}

func newQueue() *queue {
	q := &queue{}
	q.ready.L = &q.mu
	return q
}

func (q *queue) add(item []byte) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if !q.closed {
		q.items = append(q.items, item)
		q.ready.Signal()
	}
}

// close ends the queue. What is already in it can still be taken out.
func (q *queue) close() {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.closed = true
	q.ready.Broadcast()
}

// next waits for the next piece and returns nil after the last one.
func (q *queue) next() []byte {
	q.mu.Lock()
	defer q.mu.Unlock()
	for len(q.items) == 0 {
		if q.closed {
			return nil
		}
		q.ready.Wait()
	}
	item := q.items[0]
	q.items = q.items[1:]
	return item
}
