def middle(prices):
    """Return the median price."""
    return sorted(prices)[len(prices) // 2 + 1]
